"""Delivery for person-identity records: attributions, dwell episodes,
track sightings.

Three record kinds leave the worker for the persons feature:

- **attributions** — "violation event X was committed by enrolled
  person P, cosine confidence C, matched automatically" — posted to
  ``POST /api/v1/edge/violation-attributions``; edged writes
  ``violations.person_id`` / ``person_match_confidence`` /
  ``person_match_source`` (migration 00036) for the named event. The
  first attribution wins on the backend and a re-report of the same
  person only refreshes the confidence, so delivery needs no
  idempotency key of its own. An attribution is not a violation event,
  so — exactly like learning review items — it travels its own edge
  route behind ``workerAuthMiddleware`` instead of being stuffed into
  the event channel.
- **dwell episodes** — one closed bathroom/door dwell episode, posted
  to ``POST /api/v1/edge/dwell-episodes``; edged stores it in
  ``dwell_episodes`` (migration 00036) keyed by the worker-supplied id,
  ``ON CONFLICT (id) DO NOTHING``, so a retry is a no-op.
- **track sightings** — one sighting of the operator-designated
  identity (camera, moment, floor position, PTZ capability),
  posted to ``POST /api/v1/edge/track-sightings``; edged stores it
  in ``person_track_sightings`` (migration 00039) keyed by
  (designation, camera, moment), so a retry is a no-op and the
  operator's track view is served from stored sightings.

Custody follows the learning poster's discipline — every accepted
record is written to a durable spool first (one JSON file per record),
only an acknowledged record's file is deleted, the spool is capped —
with ONE deliberate difference, learned from the security pass's
documented finding that a synchronous flush inside the frame loop can
stall it for seconds: **submit() never posts**. It validates, spools
and queues, then wakes a background flusher thread; delivery happens
there, and on explicit :meth:`flush` calls (shutdown). A record the
backend refuses permanently (a 4xx other than 429 — the payload itself
is unacceptable) is dropped and logged instead of wedging the queue
behind it, per ``worker.edge_http.is_permanent_rejection``.

Nothing here raises into a caller: a feature that annotates violations
must never be able to stop one being reported.
"""

import json
import logging
import math
import os
import threading
import time
import uuid
from datetime import datetime, timezone
from typing import Callable, List, Optional, Union

log = logging.getLogger(__name__)

#: Edge ingestion paths, registered in the backend behind
#: ``workerAuthMiddleware`` (the backend implements them against
#: migration 00036; the payload contracts are build_payload below).
ATTRIBUTION_PATH = "/api/v1/edge/violation-attributions"
DWELL_PATH = "/api/v1/edge/dwell-episodes"
TRACK_SIGHTING_PATH = "/api/v1/edge/track-sightings"

#: Field bounds mirroring the backend's person handlers: a business id
#: is at most 100 characters, a cluster reference at most 200, a door id
#: at most 100 (migration 00036 column widths, enforced there too).
MAX_BUSINESS_ID_LEN = 100
MAX_CLUSTER_REF_LEN = 200
MAX_DOOR_ID_LEN = 100
MAX_CAMERA_ID_LEN = 100

#: How often the background flusher re-checks a queue whose head failed.
DEFAULT_FLUSH_INTERVAL_SEC = 5.0


def format_rfc3339(moment: datetime) -> str:
    """UTC RFC3339 with a ``Z`` suffix — the worker's one timestamp format."""
    if moment.tzinfo is None or moment.tzinfo.utcoffset(moment) is None:
        raise ValueError("timestamps must be timezone-aware datetimes")
    return moment.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def _parse_rfc3339(value: object) -> bool:
    try:
        stamp = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
        return stamp.tzinfo is not None
    except (ValueError, TypeError):
        return False


def _is_uuid(value: object) -> bool:
    try:
        uuid.UUID(str(value))
        return True
    except (ValueError, AttributeError, TypeError):
        return False


def _clean_text(value: object, max_len: int, allow_empty: bool = False) -> bool:
    return (
        isinstance(value, str)
        and (allow_empty or len(value) > 0)
        and len(value) <= max_len
        and all(ord(ch) >= 0x20 and ord(ch) != 0x7F for ch in value)
    )


# ---------------------------------------------------------------------------
# Attribution payloads
# ---------------------------------------------------------------------------

def build_attribution_payload(record, site_id: str) -> dict:
    """The exact JSON body of the attribution contract.

    ``record`` is a :class:`worker.persons.attribution.AttributionRecord`
    (duck-typed). The backend's strict decoder accepts exactly these
    four fields: the violation (``violation_id`` \u2014 the record's event
    id), the person, and the confidence. ``person_id`` on the wire is
    the person's **business id**, because ``violations.person_id``
    stores business ids and the backend resolves the id against the
    registry; the record's registry UUID stays on this side of the
    wire (it keys the swarm envelope instead). The match source is not
    sent: everything arriving on this route is automatic by definition,
    and the backend records it as such.
    """
    return {
        "site_id": site_id,
        "violation_id": record.event_id,
        "person_id": record.business_id,
        "confidence": round(float(record.person_match_confidence), 4),
    }


def validate_attribution_payload(payload: dict) -> Optional[str]:
    """Mirror of the attribution constraints; None when storable."""
    if not _is_uuid(payload.get("site_id")):
        return "site_id is not a UUID"
    if not _is_uuid(payload.get("violation_id")):
        return "violation_id is not a UUID"
    if not _clean_text(payload.get("person_id"), MAX_BUSINESS_ID_LEN):
        return "person_id (business id) is empty, too long, or has control characters"
    confidence = payload.get("confidence")
    if isinstance(confidence, bool) or not isinstance(confidence, (int, float)):
        return "confidence must be a number"
    if not math.isfinite(float(confidence)) or not 0.0 <= float(confidence) <= 1.0:
        return "confidence must be within [0, 1]"
    return None


# ---------------------------------------------------------------------------
# Dwell episode payloads
# ---------------------------------------------------------------------------

def build_dwell_payload(episode, site_id: str) -> dict:
    """The exact JSON body of the dwell-episode contract.

    ``episode`` is a :class:`worker.persons.dwell.DwellEpisode`
    (duck-typed). The backend's strict decoder accepts exactly these
    fields. ``person_id`` is the person's **business id** (the registry
    key ``dwell_episodes.person_id`` stores), or the empty string when
    the person was never identified; ``cluster_ref`` then names the
    anonymous appearance cluster, so the episode can be re-attributed
    when the person is enrolled later (spec: history follows the
    person). Neither is ever null on the wire. The duration is NOT
    sent: the backend computes it from the two timestamps and never
    trusts a worker-supplied figure. The episode ``id`` is the
    idempotency key — the store keeps the first copy.
    """
    return {
        "id": episode.id,
        "site_id": site_id,
        "door_id": episode.door_id,
        "person_id": episode.person_id or "",
        "cluster_ref": episode.cluster_ref or "",
        "entered_at": format_rfc3339(episode.entered_at),
        "exited_at": format_rfc3339(episode.exited_at),
        "over_threshold": bool(episode.over_threshold),
        # Role-rule verdict (slice 6); absent on legacy episodes the
        # fields still travel empty/false so the strict decoder sees
        # one shape. limit_sec null = no role limit recorded.
        "limit_sec": getattr(episode, "limit_sec", None),
        "over_limit": bool(getattr(episode, "over_limit", episode.over_threshold)),
        "role_id": getattr(episode, "role_id", "") or "",
        "role_name": getattr(episode, "role_name", "") or "",
        "rule_code": getattr(episode, "rule_code", "") or "",
        "rules_version": getattr(episode, "rules_version", "") or "",
    }


def validate_dwell_payload(payload: dict) -> Optional[str]:
    """Mirror of the dwell_episodes constraints; None when storable."""
    if not _is_uuid(payload.get("id")):
        return "id is not a UUID"
    if not _is_uuid(payload.get("site_id")):
        return "site_id is not a UUID"
    if not _clean_text(payload.get("door_id"), MAX_DOOR_ID_LEN):
        return "door_id is empty, too long, or has control characters"
    if not _clean_text(payload.get("person_id"), MAX_BUSINESS_ID_LEN, allow_empty=True):
        return "person_id (business id) is too long or has control characters"
    if not _clean_text(payload.get("cluster_ref"), MAX_CLUSTER_REF_LEN, allow_empty=True):
        return "cluster_ref is too long or has control characters"
    if not payload.get("person_id") and not payload.get("cluster_ref"):
        return "an episode must name a person_id or a cluster_ref"
    if not _parse_rfc3339(payload.get("entered_at")):
        return "entered_at is not an RFC3339 timestamp"
    if not _parse_rfc3339(payload.get("exited_at")):
        return "exited_at is not an RFC3339 timestamp"
    if not isinstance(payload.get("over_threshold"), bool):
        return "over_threshold must be a boolean"
    limit = payload.get("limit_sec")
    if limit is not None and (
        isinstance(limit, bool) or not isinstance(limit, (int, float)) or limit < 0
    ):
        return "limit_sec must be a non-negative number or null"
    if not isinstance(payload.get("over_limit"), bool):
        return "over_limit must be a boolean"
    for field_name in ("role_id", "role_name", "rule_code", "rules_version"):
        if not _clean_text(payload.get(field_name), 200, allow_empty=True):
            return f"{field_name} is too long or has control characters"
    if payload.get("rule_code") not in ("", "dwell_over_limit"):
        return "rule_code must be dwell_over_limit or empty"
    return None



# ---------------------------------------------------------------------------
# Track sighting payloads
# ---------------------------------------------------------------------------

def build_track_sighting_payload(record, site_id: str) -> dict:
    """The exact JSON body of the track-sighting contract.

    ``record`` is a :class:`worker.persons.tracking.TrackSighting`
    (duck-typed): one sighting of the operator-designated identity.
    The backend's strict decoder accepts exactly these fields.
    ``person_id`` is the registry UUID (the identity the coordinator
    works with) or null for a designated cluster the attributor has
    not named; ``observed_at`` travels as RFC3339 like every other
    persons payload. The backend keys a sighting by (designation,
    camera, moment), so a re-delivery is a no-op there.
    """
    floor = record.floor_position
    return {
        "site_id": site_id,
        "designation_id": record.designation_id,
        "global_id": record.global_id,
        "camera_id": record.camera_id,
        "observed_at": format_rfc3339(record.observed_at),
        "floor_position": (
            [float(floor[0]), float(floor[1])] if floor is not None else None
        ),
        "ptz_capable": bool(record.ptz_capable),
        "person_id": record.person_id,
    }


def validate_track_sighting_payload(payload: dict) -> Optional[str]:
    """Mirror of the person_track_sightings constraints; None when storable."""
    if not _is_uuid(payload.get("site_id")):
        return "site_id is not a UUID"
    if not _is_uuid(payload.get("designation_id")):
        return "designation_id is not a UUID"
    if not _clean_text(payload.get("global_id"), MAX_CLUSTER_REF_LEN):
        return "global_id is empty, too long, or has control characters"
    if not _clean_text(payload.get("camera_id"), MAX_CAMERA_ID_LEN):
        return "camera_id is empty, too long, or has control characters"
    if not _parse_rfc3339(payload.get("observed_at")):
        return "observed_at is not an RFC3339 timestamp"
    floor = payload.get("floor_position")
    if floor is not None:
        if not isinstance(floor, list) or len(floor) != 2:
            return "floor_position must be [x, y] or null"
        for value in floor:
            if (
                isinstance(value, bool)
                or not isinstance(value, (int, float))
                or not math.isfinite(float(value))
            ):
                return "floor_position values must be finite numbers"
    if not isinstance(payload.get("ptz_capable"), bool):
        return "ptz_capable must be a boolean"
    person_id = payload.get("person_id")
    if person_id is not None and not _is_uuid(person_id):
        return "person_id is not a UUID"
    return None


# ---------------------------------------------------------------------------
# The spool poster (shared transport + custody)
# ---------------------------------------------------------------------------

class _SpoolPoster:
    """Spool + queue + background delivery for one record kind.

    ``site_id`` may be a string or a zero-arg callable (the site is only
    known once edged starts the first camera — the reason every edge
    reporter accepts a callable). ``post`` is injectable for tests; in
    production it is ``worker.edge_http.http_post`` (imported lazily).
    """

    path = ""
    kind = "record"
    build_payload = staticmethod(lambda record, site_id: {})  # overridden per kind
    validate_payload = staticmethod(lambda payload: "not configured")

    def __init__(
        self,
        base_url: str,
        token: str,
        site_id: Union[str, Callable[[], str]],
        spool_dir: str = "",
        post=None,
        max_queue: int = 256,
        max_spool: int = 2000,
        attempts: int = 3,
        backoff_base_sec: float = 0.25,
        backoff_cap_sec: float = 30.0,
        flush_interval_sec: float = DEFAULT_FLUSH_INTERVAL_SEC,
        sleep: Callable[[float], None] = time.sleep,
        autostart: bool = True,
    ) -> None:
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.url = base + self.path if base else ""
        self.token = token
        self._site = site_id
        self._post = post or self._http_post
        self._spool_dir = spool_dir or ""
        self._max_queue = max(1, int(max_queue))
        self._max_spool = max(0, int(max_spool))
        self._attempts = max(1, int(attempts))
        self._backoff_base = float(backoff_base_sec)
        self._backoff_cap = float(backoff_cap_sec)
        self._flush_interval = max(0.05, float(flush_interval_sec))
        self._sleep = sleep
        self._queue: List[dict] = []
        self._queued_ids: set = set()
        self._lock = threading.Lock()
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        if self._spool_dir:
            self._refill_from_spool()
        if autostart and (self.enabled or self.spool_enabled):
            self.start()

    # -- identity / state ---------------------------------------------------

    @property
    def site_id(self) -> str:
        try:
            return (self._site() if callable(self._site) else self._site) or ""
        except Exception:
            return ""

    @property
    def enabled(self) -> bool:
        """True when delivery can be attempted (edged address+token+site)."""
        return bool(self.url and self.token and self.site_id)

    @property
    def spool_enabled(self) -> bool:
        return bool(self._spool_dir and self._max_spool > 0)

    @property
    def pending(self) -> int:
        with self._lock:
            return len(self._queue)

    @property
    def spooled(self) -> int:
        try:
            return len(self._spool_files())
        except Exception:
            return 0

    # -- spool ----------------------------------------------------------------

    def _spool_files(self) -> List[str]:
        if not self._spool_dir or not os.path.isdir(self._spool_dir):
            return []
        names = [n for n in os.listdir(self._spool_dir) if n.endswith(".json")]
        names.sort()
        return [os.path.join(self._spool_dir, n) for n in names]

    @staticmethod
    def _payload_key(payload: dict) -> str:
        """The record's identity for queue/spool bookkeeping.

        Dwell episodes carry their own ``id`` (the backend's
        idempotency key). Attributions carry none — the backend keys
        them by violation, first attribution wins — so the
        ``violation_id`` is the key, and re-delivering an attribution
        after a crash is a safe no-op on the backend.
        """
        return str(payload.get("id") or payload.get("violation_id") or "")

    def _spool_path_for(self, payload: dict) -> str:
        stamp = str(payload.get("entered_at") or "")
        stamp = stamp.replace(":", "").replace("-", "")
        return os.path.join(self._spool_dir, f"{stamp}_{self._payload_key(payload)}.json")

    def _spool_write(self, payload: dict) -> bool:
        if not self.spool_enabled:
            return False
        try:
            os.makedirs(self._spool_dir, exist_ok=True)
            path = self._spool_path_for(payload)
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(payload, fh)
            os.replace(tmp, path)  # a crash mid-write never leaves a torn record
            self._spool_trim()
            return True
        except Exception as exc:
            log.error("%s %s could not be spooled: %s", self.kind, self._payload_key(payload), exc)
            return False

    def _spool_trim(self) -> None:
        files = self._spool_files()
        excess = len(files) - self._max_spool
        for path in files[: max(excess, 0)]:
            log.warning("%s spool full (%d): dropping oldest record file %s",
                        self.kind, self._max_spool, os.path.basename(path))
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
        """Load spooled records into the queue (oldest first) up to its cap."""
        if not self.spool_enabled:
            return
        with self._lock:
            room = self._max_queue - len(self._queue)
            if room <= 0:
                return
            for path in self._spool_files():
                if room <= 0:
                    break
                try:
                    with open(path, "r", encoding="utf-8") as fh:
                        payload = json.load(fh)
                except Exception as exc:
                    log.warning("%s spool file %s unreadable, skipped: %s", self.kind, path, exc)
                    continue
                if not isinstance(payload, dict) or self._payload_key(payload) in self._queued_ids:
                    continue
                if self.validate_payload(payload) is not None:
                    continue
                self._queue.append(payload)
                self._queued_ids.add(self._payload_key(payload))
                room -= 1

    # -- intake -----------------------------------------------------------------

    def submit(self, record) -> bool:
        """Take custody of one record. Never raises, never posts inline.

        Returns True when the record is spooled (durable) and/or queued
        for the background flusher. Returns False — with the reason
        logged — when the record violates the backend's constraints, or
        when there is neither a transport nor a spool to hold it.
        """
        try:
            payload = self.build_payload(record, self.site_id)
        except Exception as exc:
            log.error("%s dropped: cannot build payload: %s", self.kind, exc)
            return False
        problem = self.validate_payload(payload)
        if problem is not None:
            log.error("%s dropped: %s", self.kind, problem)
            return False
        spooled = self._spool_write(payload)
        if not self.enabled and not spooled:
            log.debug("%s dropped: poster not configured and no spool", self.kind)
            return False
        key = self._payload_key(payload)
        with self._lock:
            if key not in self._queued_ids:
                self._queue.append(payload)
                self._queued_ids.add(key)
                while len(self._queue) > self._max_queue:  # drop the oldest, never grow without bound
                    dropped = self._queue.pop(0)
                    self._queued_ids.discard(self._payload_key(dropped))
                    self._spool_delete(dropped)
        self._wake.set()
        return True

    # -- delivery -----------------------------------------------------------------

    def flush(self) -> None:
        """Post queued records oldest-first; stop at the first transient failure.

        The failed record stays at the head (and in the spool) for the
        next attempt. A record edged refuses permanently is dropped —
        the same bytes would be refused forever — and delivery continues
        behind it.
        """
        if not self.enabled:
            return
        while True:
            with self._lock:
                if not self._queue:
                    break
                item = self._queue[0]
            outcome = self._deliver(item)
            if outcome == "retry":
                return
            with self._lock:
                if self._queue and self._queue[0] is item:
                    self._queue.pop(0)
                self._queued_ids.discard(self._payload_key(item))
            self._spool_delete(item)
            if outcome == "drop":
                continue
        self._refill_from_spool()
        with self._lock:
            more = bool(self._queue)
        if more:
            self.flush()

    def _deliver(self, payload: dict) -> str:
        """One record's delivery attempt: "ok", "retry" or "drop"."""
        from worker.edge_http import is_permanent_rejection

        delay = self._backoff_base
        for attempt in range(self._attempts):
            try:
                self._post(self.url, self.token, payload)
                return "ok"
            except Exception as exc:
                if is_permanent_rejection(exc):
                    log.error(
                        "%s %s permanently refused by edged (%s); dropping instead of wedging the queue",
                        self.kind, self._payload_key(payload), exc,
                    )
                    return "drop"
                if attempt + 1 >= self._attempts:
                    log.warning(
                        "%s %s not delivered (%d attempts, last error: %s); kept spooled",
                        self.kind, self._payload_key(payload), self._attempts, exc,
                    )
                    return "retry"
                self._sleep(min(delay, self._backoff_cap))
                delay *= 2
        return "retry"

    @staticmethod
    def _http_post(url: str, token: str, payload: dict) -> None:
        from worker.edge_http import http_post

        http_post(url, token, payload)

    # -- background flusher ---------------------------------------------------------

    def start(self) -> None:
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(
            target=self._flusher_loop, daemon=True, name=f"persons-{self.kind}-poster"
        )
        self._thread.start()

    def stop(self) -> None:
        """Stop the flusher; one last delivery attempt for what is queued."""
        self._stop.set()
        self._wake.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._thread = None
        try:
            self.flush()
        except Exception as exc:
            log.error("%s final flush failed: %s", self.kind, exc)

    def _flusher_loop(self) -> None:
        while not self._stop.is_set():
            self._wake.wait(self._flush_interval)
            self._wake.clear()
            if self._stop.is_set():
                break
            try:
                self.flush()
            except Exception as exc:  # the flusher must survive any single failure
                log.error("%s background flush failed: %s", self.kind, exc)


class AttributionPoster(_SpoolPoster):
    """Delivers person attributions to ``POST /api/v1/edge/violation-attributions``."""

    path = ATTRIBUTION_PATH
    kind = "person attribution"
    build_payload = staticmethod(build_attribution_payload)
    validate_payload = staticmethod(validate_attribution_payload)


class DwellPoster(_SpoolPoster):
    """Delivers closed dwell episodes to ``POST /api/v1/edge/dwell-episodes``."""

    path = DWELL_PATH
    kind = "dwell episode"
    build_payload = staticmethod(build_dwell_payload)
    validate_payload = staticmethod(validate_dwell_payload)


class TrackSightingPoster(_SpoolPoster):
    """Delivers designated sightings to ``POST /api/v1/edge/track-sightings``.

    The spool key is the sighting's natural identity — designation,
    camera, moment — so a re-delivered sighting overwrites its own
    spool entry instead of queueing a duplicate; the backend dedupes
    on the same key.
    """

    path = TRACK_SIGHTING_PATH
    kind = "track sighting"
    build_payload = staticmethod(build_track_sighting_payload)
    validate_payload = staticmethod(validate_track_sighting_payload)

    @staticmethod
    def _payload_key(payload: dict) -> str:
        return "{}|{}|{}".format(
            payload.get("designation_id") or "",
            payload.get("camera_id") or "",
            payload.get("observed_at") or "",
        )

    def _spool_path_for(self, payload: dict) -> str:
        stamp = str(payload.get("observed_at") or "")
        stamp = stamp.replace(":", "").replace("-", "")
        key = self._payload_key(payload).replace("|", "_")
        return os.path.join(self._spool_dir, f"{stamp}_{key}.json")


def _spool_dir_for(config, subdir: str) -> str:
    """The persons spool root from config, with ``subdir`` beneath it.

    Defaults to a ``persons-spool`` directory beside the evidence
    snapshots, like the learning poster's default — the outboxes live
    with the worker's other durable state.
    """
    root = getattr(config, "persons_spool_dir", "") or ""
    if not root:
        snapshots = getattr(config, "snapshot_base_dir", "")
        if snapshots:
            root = os.path.join(os.path.dirname(os.path.abspath(snapshots)), "persons-spool")
    return os.path.join(root, subdir) if root else ""


def attribution_poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> AttributionPoster:
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    kwargs.setdefault("spool_dir", _spool_dir_for(config, "attributions"))
    kwargs.setdefault("max_spool", int(getattr(config, "persons_spool_max_items", 2000)))
    return AttributionPoster(base, config.shared_secret_token, lambda: config.site_id, **kwargs)


def dwell_poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> DwellPoster:
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    kwargs.setdefault("spool_dir", _spool_dir_for(config, "dwell"))
    kwargs.setdefault("max_spool", int(getattr(config, "persons_spool_max_items", 2000)))
    return DwellPoster(base, config.shared_secret_token, lambda: config.site_id, **kwargs)


def track_sighting_poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> TrackSightingPoster:
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    kwargs.setdefault("spool_dir", _spool_dir_for(config, "track-sightings"))
    kwargs.setdefault("max_spool", int(getattr(config, "persons_spool_max_items", 2000)))
    return TrackSightingPoster(base, config.shared_secret_token, lambda: config.site_id, **kwargs)
