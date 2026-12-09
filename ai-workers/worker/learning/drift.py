"""Drift watch, worker side: notice when a camera's confidence
distribution shifts, and report it — with its site — before the
camera's inferences poison the feedback pool (design doc s.6).

Why this module exists: the backend's ``learning_drift_flags`` carried
no site until migration 00038, so model-status could not scope flags to
a caller's sites and the security pass served them to admins only as an
interim mitigation. The missing half was a producer that records the
site with every flag. This is that producer:

- :class:`CameraDriftTracker` learns one camera's baseline confidence
  distribution from its first samples (mean confidence and the share of
  low-confidence detections), then compares each fresh window against
  it. A mean shift or a low-confidence-share jump beyond the configured
  thresholds — with enough samples to believe either — is drift: new
  lighting, a moved camera, a new SKU on the line.
- :class:`DriftMonitor` owns one tracker per camera and turns a drift
  signal into a :class:`DriftFlag` naming the worker's site, the camera
  and a human-readable reason, delivered through :class:`DriftPoster`.
- :class:`DriftPoster` follows the learning poster's custody
  discipline — durable spool first, only an acknowledged flag's file is
  deleted, the spool is capped — with the persons poster's lesson
  applied: ``submit()`` never posts inline (a synchronous flush once
  stalled the frame loop for seconds); a background flusher delivers,
  and a payload edged refuses permanently is dropped, never wedging
  the queue behind it.

Nothing here raises into a caller: a drift report is advisory, and a
camera pipeline must never stop because its drift watch failed.
"""

import json
import logging
import math
import os
import threading
import time
import uuid
from collections import deque
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable, Iterable, List, Optional

log = logging.getLogger(__name__)

#: The drift ingestion path, registered in the backend behind
#: ``workerAuthMiddleware``.
DRIFT_PATH = "/api/v1/edge/learning/drift-flags"

# Payload bounds mirroring the backend's drift handler (which mirrors
# migration 00034's columns plus the 00038 site column).
MAX_CAMERA_ID_LEN = 100
MAX_CAMERA_NAME_LEN = 200
MAX_REASON_LEN = 1000

# Defaults: a camera must show a clear distribution change, not noise.
DEFAULT_MEAN_SHIFT = 0.15
DEFAULT_LOW_CONF_SHIFT = 0.20
DEFAULT_LOW_CONF_THRESHOLD = 0.5
DEFAULT_BASELINE_SAMPLES = 200
DEFAULT_WINDOW_SAMPLES = 100
DEFAULT_MIN_WINDOW = 30
DEFAULT_COOLDOWN_SEC = 3600.0


def format_rfc3339(moment: datetime) -> str:
    """Format an aware datetime as a UTC RFC3339 string (``...Z``)."""
    if moment.tzinfo is None or moment.tzinfo.utcoffset(moment) is None:
        raise ValueError("timestamps must be timezone-aware datetimes")
    return moment.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


@dataclass
class DriftFlag:
    """One camera whose confidence distribution shifted.

    ``id`` is producer-supplied so a retried delivery is a no-op on the
    backend; ``site_id`` is the whole point of the record — the flag is
    scoped to the site from birth.
    """

    id: str
    site_id: str
    camera_id: str
    camera_name: str
    reason: str
    detected_at: datetime


def build_payload(flag: DriftFlag) -> dict:
    return {
        "id": flag.id,
        "site_id": flag.site_id,
        "camera_id": flag.camera_id,
        "camera_name": flag.camera_name,
        "reason": flag.reason,
        "detected_at": format_rfc3339(flag.detected_at),
    }


def _is_uuid(value: object) -> bool:
    if not isinstance(value, str):
        return False
    try:
        uuid.UUID(value)
    except (ValueError, AttributeError, TypeError):
        return False
    return True


def _clean_text(value: object, max_len: int) -> bool:
    if not isinstance(value, str) or len(value) > max_len:
        return False
    return all(0x20 <= ord(ch) != 0x7F for ch in value)


def validate_payload(payload: dict) -> Optional[str]:
    """Mirror the backend's drift-ingestion validation; a payload the
    backend would refuse is dropped at the source, never spooled."""
    if not _is_uuid(payload.get("id")):
        return "id must be a UUID"
    if not _is_uuid(payload.get("site_id")):
        return "site_id must be a UUID"
    camera_id = payload.get("camera_id")
    if not camera_id or not _clean_text(camera_id, MAX_CAMERA_ID_LEN):
        return "camera_id is missing or invalid"
    if not _clean_text(payload.get("camera_name", ""), MAX_CAMERA_NAME_LEN):
        return "camera_name is invalid"
    reason = payload.get("reason")
    if not reason or not _clean_text(reason, MAX_REASON_LEN):
        return "reason is missing or invalid"
    detected = payload.get("detected_at")
    if not isinstance(detected, str) or not detected:
        return "detected_at is missing"
    try:
        parsed = datetime.fromisoformat(detected.replace("Z", "+00:00"))
    except ValueError:
        return "detected_at is not a timestamp"
    if parsed.tzinfo is None:
        return "detected_at must be timezone-aware"
    return None


class CameraDriftTracker:
    """Baseline-vs-window confidence distribution watch for one camera.

    The first ``baseline_samples`` confidences freeze the baseline
    (mean + low-confidence share). After that, confidences collect in a
    rolling window; once the window holds ``min_window`` samples it is
    judged and cleared: drift when the window's mean moved at least
    ``mean_shift`` from the baseline mean, or its low-confidence share
    rose at least ``low_conf_shift``. Judging clears the window either
    way, so a verdict is always about fresh evidence.
    """

    def __init__(
        self,
        mean_shift: float = DEFAULT_MEAN_SHIFT,
        low_conf_shift: float = DEFAULT_LOW_CONF_SHIFT,
        low_conf_threshold: float = DEFAULT_LOW_CONF_THRESHOLD,
        baseline_samples: int = DEFAULT_BASELINE_SAMPLES,
        window_samples: int = DEFAULT_WINDOW_SAMPLES,
        min_window: int = DEFAULT_MIN_WINDOW,
    ):
        self._mean_shift = mean_shift
        self._low_conf_shift = low_conf_shift
        self._low_conf_threshold = low_conf_threshold
        self._baseline_samples = baseline_samples
        self._min_window = min_window
        self._baseline_count = 0
        self._baseline_sum = 0.0
        self._baseline_low = 0
        self._window: deque = deque(maxlen=window_samples)

    @property
    def baseline_ready(self) -> bool:
        return self._baseline_count >= self._baseline_samples

    def _baseline_stats(self) -> tuple:
        n = self._baseline_count
        return self._baseline_sum / n, self._baseline_low / n

    def observe(self, confidences: Iterable[float]) -> Optional[str]:
        """Feed detection confidences; return a drift reason or None."""
        for conf in confidences:
            if conf is None or (isinstance(conf, float) and math.isnan(conf)):
                continue
            if not self.baseline_ready:
                self._baseline_count += 1
                self._baseline_sum += conf
                if conf < self._low_conf_threshold:
                    self._baseline_low += 1
                continue
            self._window.append(conf)
        if not self.baseline_ready or len(self._window) < self._min_window:
            return None
        base_mean, base_low = self._baseline_stats()
        n = len(self._window)
        win_mean = sum(self._window) / n
        win_low = sum(1 for c in self._window if c < self._low_conf_threshold) / n
        self._window.clear()
        mean_delta = win_mean - base_mean
        if abs(mean_delta) >= self._mean_shift:
            return (
                f"mean confidence shifted {mean_delta:+.2f} "
                f"(baseline {base_mean:.2f}, window {win_mean:.2f}, n={n})"
            )
        low_delta = win_low - base_low
        if low_delta >= self._low_conf_shift:
            return (
                f"low-confidence share rose {low_delta:+.2f} "
                f"(baseline {base_low:.2f}, window {win_low:.2f}, n={n})"
            )
        return None


class DriftPoster:
    """Spool-first delivery of drift flags to edged.

    Mirrors the learning review poster's custody: every accepted flag
    is written to the spool before it is queued, only an acknowledged
    flag's file is deleted, the spool is capped oldest-first, and a
    restart reloads whatever is still spooled. Delivery happens on a
    background flusher thread — submit() itself never touches the
    network. When the poster is not configured (no edged address /
    token / site) it still spools when a spool dir is set; with neither
    transport nor spool, submit() returns False and the flag is dropped,
    logged, never fatal.
    """

    def __init__(
        self,
        base_url: str,
        token: str,
        site_id: Callable[[], str],
        spool_dir: str = "",
        max_spool: int = 2000,
        post: Optional[Callable[[str, str, dict], None]] = None,
        attempts: int = 3,
        backoff_base: float = 0.5,
        backoff_cap: float = 8.0,
        sleep: Callable[[float], None] = time.sleep,
    ):
        self._base_url = (base_url or "").rstrip("/")
        self._token = token or ""
        self._site_id = site_id
        self._spool_dir = spool_dir or ""
        self._max_spool = max(1, max_spool)
        self._post = post or self._http_post
        self._attempts = max(1, attempts)
        self._backoff_base = backoff_base
        self._backoff_cap = backoff_cap
        self._sleep = sleep
        self._lock = threading.Lock()
        self._queue: List[dict] = []
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        if self._spool_dir:
            os.makedirs(self._spool_dir, exist_ok=True)
            self._refill_from_spool()

    @property
    def url(self) -> str:
        return self._base_url + DRIFT_PATH if self._base_url else ""

    @property
    def site_id(self) -> str:
        try:
            return self._site_id() or ""
        except Exception:
            return ""

    @property
    def enabled(self) -> bool:
        return bool(self._base_url and self._token and self.site_id)

    @property
    def pending(self) -> int:
        with self._lock:
            return len(self._queue)

    # -- spool -------------------------------------------------------

    def _spool_files(self) -> List[str]:
        if not self._spool_dir or not os.path.isdir(self._spool_dir):
            return []
        return sorted(
            os.path.join(self._spool_dir, name)
            for name in os.listdir(self._spool_dir)
            if name.endswith(".json")
        )

    def _spool_path_for(self, payload: dict) -> str:
        return os.path.join(self._spool_dir, f"drift-{payload['id']}.json")

    def _spool_write(self, payload: dict) -> bool:
        if not self._spool_dir:
            return False
        try:
            tmp = self._spool_path_for(payload) + ".tmp"
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(payload, fh)
            os.replace(tmp, self._spool_path_for(payload))
            self._spool_trim()
            return True
        except OSError as exc:
            log.warning("drift flag %s could not be spooled: %s", payload.get("id"), exc)
            return False

    def _spool_trim(self) -> None:
        files = self._spool_files()
        for path in files[: max(0, len(files) - self._max_spool)]:
            self._spool_delete_path(path)

    def _spool_delete_path(self, path: str) -> None:
        try:
            os.unlink(path)
        except OSError:
            pass

    def _spool_delete(self, payload: dict) -> None:
        if self._spool_dir:
            self._spool_delete_path(self._spool_path_for(payload))

    def _refill_from_spool(self) -> None:
        for path in self._spool_files():
            try:
                with open(path, "r", encoding="utf-8") as fh:
                    payload = json.load(fh)
            except (OSError, ValueError):
                continue
            if validate_payload(payload) is None:
                with self._lock:
                    self._queue.append(payload)

    # -- delivery ----------------------------------------------------

    def submit(self, flag: DriftFlag) -> bool:
        """Validate, spool and queue one flag. Never posts inline."""
        payload = build_payload(flag)
        problem = validate_payload(payload)
        if problem is not None:
            log.warning("drift flag dropped at the source: %s", problem)
            return False
        spooled = self._spool_write(payload)
        if not self.enabled and not spooled:
            log.warning("drift flag %s dropped: poster unconfigured and no spool", flag.id)
            return False
        with self._lock:
            self._queue.append(payload)
        self._ensure_flusher()
        self._wake.set()
        return True

    def _ensure_flusher(self) -> None:
        if not self.enabled:
            return
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop.clear()
            self._thread = threading.Thread(target=self._flush_loop, name="drift-poster", daemon=True)
            self._thread.start()

    def _flush_loop(self) -> None:
        while not self._stop.is_set():
            self._wake.wait(timeout=1.0)
            self._wake.clear()
            self.flush()

    def flush(self) -> None:
        """Deliver everything queued, oldest first. A flag edged refuses
        permanently is dropped (and unspooled) instead of wedging the
        queue; a transient failure keeps the flag spooled for the next
        flush or the next process."""
        from worker.edge_http import is_permanent_rejection

        while True:
            with self._lock:
                if not self._queue:
                    return
                payload = self._queue[0]
            if not self.enabled:
                return
            try:
                delivered = self._deliver(payload)
            except Exception as exc:  # delivery must never raise into a caller
                if is_permanent_rejection(exc):
                    delivered = True  # drop it: the payload itself is refused
                    log.warning("drift flag %s permanently refused, dropped: %s", payload.get("id"), exc)
                else:
                    log.warning("drift flag %s delivery failed: %s", payload.get("id"), exc)
                    return
            if not delivered:
                return
            with self._lock:
                if self._queue and self._queue[0] is payload:
                    self._queue.pop(0)
            self._spool_delete(payload)

    def _deliver(self, payload: dict) -> bool:
        delay = self._backoff_base
        for attempt in range(self._attempts):
            try:
                self._post(self.url, self._token, payload)
                return True
            except Exception as exc:
                from worker.edge_http import is_permanent_rejection

                if is_permanent_rejection(exc):
                    raise
                if attempt + 1 >= self._attempts:
                    log.warning(
                        "drift flag %s not delivered (%d attempts, last error: %s); kept spooled",
                        payload.get("id"), self._attempts, exc,
                    )
                    return False
                self._sleep(min(delay, self._backoff_cap))
                delay *= 2
        return False

    def close(self) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None:
            self._thread.join(timeout=2.0)

    @staticmethod
    def _http_post(url: str, token: str, payload: dict) -> None:
        from worker.edge_http import http_post

        http_post(url, token, payload)


class DriftMonitor:
    """One tracker per camera; drift signals become site-stamped flags.

    A per-camera cooldown keeps a persistently shifted camera from
    flooding the flag list: the flag asks for recalibration, and one
    open flag per camera per cooldown is that ask.
    """

    def __init__(
        self,
        poster: DriftPoster,
        site_id: Callable[[], str],
        cooldown_sec: float = DEFAULT_COOLDOWN_SEC,
        clock: Callable[[], float] = time.monotonic,
        tracker_factory: Optional[Callable[[], CameraDriftTracker]] = None,
    ):
        self._poster = poster
        self._site_id = site_id
        self._cooldown_sec = cooldown_sec
        self._clock = clock
        self._tracker_factory = tracker_factory or CameraDriftTracker
        self._trackers: dict = {}
        self._last_flagged: dict = {}

    def observe(self, camera_id: str, camera_name: str,
                confidences: Iterable[float], now: Optional[datetime] = None) -> Optional[DriftFlag]:
        """Feed one batch of detection confidences for a camera.

        Returns the flag when one was submitted, else None. Never raises.
        """
        try:
            tracker = self._trackers.get(camera_id)
            if tracker is None:
                tracker = self._tracker_factory()
                self._trackers[camera_id] = tracker
            reason = tracker.observe(confidences)
            if reason is None:
                return None
            moment = self._clock()
            last = self._last_flagged.get(camera_id)
            if last is not None and moment - last < self._cooldown_sec:
                return None
            site_id = self._site_id() or ""
            if not site_id:
                log.warning("drift on camera %s not reported: no site bound yet", camera_id)
                return None
            flag = DriftFlag(
                id=str(uuid.uuid4()),
                site_id=site_id,
                camera_id=camera_id,
                camera_name=camera_name,
                reason=reason,
                detected_at=now or datetime.now(timezone.utc),
            )
            if self._poster.submit(flag):
                self._last_flagged[camera_id] = moment
                return flag
            return None
        except Exception as exc:  # the watch must never break its caller
            log.warning("drift observation for camera %s failed: %s", camera_id, exc)
            return None


def poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> DriftPoster:
    """Build a drift poster from a WorkerConfig, mirroring the learning
    review poster's wiring: the HTTP base from ``EDGED_HTTP_ADDR`` (or
    ``base_url``), the token and site from the config, and a
    ``drift-spool`` directory beside the learning spool."""
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    spool_dir = kwargs.pop("spool_dir", None)
    if spool_dir is None:
        learning_dir = getattr(config, "learning_spool_dir", "") or ""
        if learning_dir:
            spool_dir = os.path.join(os.path.dirname(os.path.abspath(learning_dir)), "drift-spool")
        else:
            snapshots = getattr(config, "snapshot_base_dir", "")
            if snapshots:
                spool_dir = os.path.join(os.path.dirname(os.path.abspath(snapshots)), "drift-spool")
            else:
                spool_dir = ""
    max_spool = kwargs.pop("max_spool", None)
    if max_spool is None:
        max_spool = int(getattr(config, "learning_spool_max_items", 2000))
    return DriftPoster(
        base,
        config.shared_secret_token,
        lambda: config.site_id,
        spool_dir=spool_dir,
        max_spool=max_spool,
        **kwargs,
    )


def monitor_from_config(config, base_url: Optional[str] = None, **kwargs) -> DriftMonitor:
    """Build the drift monitor from a WorkerConfig: tracker thresholds
    and the cooldown come from the ``learning_drift_*`` fields."""
    poster = poster_from_config(config, base_url=base_url)
    tracker_factory = lambda: CameraDriftTracker(  # noqa: E731 - a factory reads better than a partial here
        mean_shift=float(getattr(config, "learning_drift_mean_shift", DEFAULT_MEAN_SHIFT)),
        low_conf_shift=float(getattr(config, "learning_drift_low_conf_shift", DEFAULT_LOW_CONF_SHIFT)),
        low_conf_threshold=float(getattr(config, "learning_drift_low_conf_threshold", DEFAULT_LOW_CONF_THRESHOLD)),
        baseline_samples=int(getattr(config, "learning_drift_baseline_samples", DEFAULT_BASELINE_SAMPLES)),
        window_samples=int(getattr(config, "learning_drift_window_samples", DEFAULT_WINDOW_SAMPLES)),
    )
    return DriftMonitor(
        poster,
        lambda: config.site_id,
        cooldown_sec=float(getattr(config, "learning_drift_cooldown_sec", DEFAULT_COOLDOWN_SEC)),
        tracker_factory=tracker_factory,
        **kwargs,
    )
