"""Per-zone occupancy timers: how long a zone has been occupied or empty, and how long each person stays.

Pure logic with no I/O, so it can be tested with a fake clock. It works at zone level: the numbers describe
the place and the people currently in it by track number, never a named person's activity history.
"""
import json
import logging
import os
import threading
import time
import uuid
from typing import Dict, List, Optional, Set
from worker.tuning import tunable
from worker.edge_http import http_get, http_post, is_permanent_rejection

log = logging.getLogger(__name__)


class ZoneTimer:
    def __init__(self, grace_sec: float = tunable("ZONE_GRACE_SEC", 3.0), flush_every_sec: float = tunable("ZONE_FLUSH_SEC", 15.0), max_step_sec: float = tunable("ZONE_MAX_STEP_SEC", 2.0), min_visit_sec: float = tunable("ZONE_MIN_VISIT_SEC", 2.0)):
        self.grace = grace_sec            # a person who drops out of detection for less than this is still "there"
        self.flush_every = flush_every_sec
        self.min_visit = min_visit_sec    # a visit counts only once somebody has stayed this long: a one-frame flicker is not a visit
        self.max_step = max_step_sec      # a stalled stream must not be counted as time spent
        self.reset()

    def reset(self) -> None:
        self._started_at: Optional[float] = None      # monotonic time monitoring began
        self._last_update: Optional[float] = None
        self._last_present: Optional[float] = None    # monotonic time somebody was last seen inside
        self._state_since: Optional[float] = None
        self._tracks: Dict[int, list] = {}            # track id -> [first_in, last_in, counted_as_visit]
        self._open: Optional[dict] = None
        self._closed: List[dict] = []
        self._last_flush = 0.0

    # -- feeding ---------------------------------------------------------------------------------
    def update(self, now: float, wall_now: float, track_ids: Set[int]) -> None:
        if self._started_at is None:
            self._started_at = now
            self._state_since = now
        dt = 0.0 if self._last_update is None else min(max(now - self._last_update, 0.0), self.max_step)
        self._last_update = now
        for tid in track_ids:
            if tid not in self._tracks:
                self._tracks[tid] = [now, now, False]
            self._tracks[tid][1] = now
        # people who have been gone longer than the grace period have left
        for tid in [t for t, v in self._tracks.items() if now - v[1] > self.grace]:
            del self._tracks[tid]
        if track_ids:
            for tid in track_ids:
                tr = self._tracks[tid]
                if not tr[2] and now - tr[0] >= self.min_visit and self._open is not None:
                    tr[2] = True
                    self._open["visits"] += 1
            if self._open is None:
                self._open = {"interval_id": str(uuid.uuid4()), "started_at": wall_now, "ended_at": wall_now,
                              "peak_people": 0, "person_seconds": 0.0, "visits": 0, "_mono_start": now}
                self._state_since = now
                self._last_flush = now
            self._last_present = now
            self._open["peak_people"] = max(self._open["peak_people"], len(track_ids))
            self._open["person_seconds"] += dt * len(track_ids)
            self._open["ended_at"] = wall_now
        elif self._open is not None and self._last_present is not None and now - self._last_present > self.grace:
            self._close(now)

    def _close(self, now: float) -> None:
        o = self._open
        o["open"] = False
        self._closed.append(o)
        self._open = None
        self._state_since = self._last_present  # empty since the last moment somebody was seen

    # -- reading ---------------------------------------------------------------------------------
    def snapshot(self, now: float) -> dict:
        occupied = self._open is not None
        since = self._state_since if self._state_since is not None else now
        return {
            "occupied": occupied,
            "people": len([1 for v in self._tracks.values() if now - v[1] <= self.grace]),
            "state_sec": round(max(now - since, 0.0), 1),
            # False until we have actually seen the zone occupied once: "empty" then means "empty since we started watching"
            "seen_occupied": self._last_present is not None,
            "watching_sec": round(max(now - (self._started_at if self._started_at is not None else now), 0.0), 1),
            "dwell_sec": {tid: round(max(v[1] - v[0], 0.0), 1) for tid, v in self._tracks.items()},
        }

    def dwell_of(self, track_id: int, now: float) -> Optional[float]:
        t = self._tracks.get(track_id)
        return None if t is None else round(max(t[1] - t[0], 0.0), 1)

    def drain(self, now: float, force: bool = False) -> List[dict]:
        """Intervals to send to the server: every closed one, plus the open one now and then (it is upserted by id)."""
        out = [self._public(i) for i in self._closed]
        self._closed = []
        if self._open is not None and (force or now - self._last_flush >= self.flush_every):
            out.append(self._public(self._open, open_=True))
            self._last_flush = now
        elif out:
            self._last_flush = now
        return out

    def finish(self, now: float, wall_now: float) -> List[dict]:
        """Camera stopped or the zone was replaced: close the running interval so nothing is lost."""
        if self._open is not None:
            self._close(now)
        return self.drain(now, force=True)

    @staticmethod
    def _public(i: dict, open_: bool = False) -> dict:
        return {"interval_id": i["interval_id"], "started_at": i["started_at"], "ended_at": i["ended_at"],
                "peak_people": i["peak_people"], "person_seconds": round(i["person_seconds"], 1),
                "visits": i["visits"], "open": open_}


class ZoneActivityReporter:
    """Sends occupancy intervals to the server (edged) in the background.

    One class serves every periodic edge stream the frame loop feeds —
    zone activity, heatmap batches, gate crossings, safety signals and
    capability reports (pipeline.py builds five instances, one per
    path). Its payloads arrive ready-made (two submit shapes, no
    record->payload build step, no backend-validation mirror, no stable
    record key), which is why it implements the worker's spool-first
    discipline locally instead of on worker/spool_poster.py's
    record-oriented base — bending the base around keyless payloads
    would distort both. The discipline itself is identical:

    - submit()/submit_payload() never post inline. They queue the
      payload, spool it first when a spool dir is configured, and wake
      a background flusher thread. This reporter originally flushed
      synchronously on every submit, so a dead edged cost the frame
      loop one HTTP timeout per queued payload — one of the stalls
      behind the security pass's (PR #33) frame-loop finding.
    - Delivery is one attempt per payload per pass, oldest first: a
      transient failure keeps the payload at the head for the next
      pass (the flusher retries on its interval and on the next
      submit); a payload edged refuses permanently (4xx other than
      429) is dropped and logged instead of wedging the queue.
    - Queue and spool are both bounded, oldest dropped first; only an
      acknowledged payload's spool file is deleted, so a restart
      reloads whatever was still waiting.
    - flush() remains for explicit callers (shutdown, tests); stop()
      halts the flusher and makes one final delivery attempt.

    Nothing here raises into a caller.
    """

    def __init__(self, base_url: str, token: str, site_id: str, post=None, max_queue: int = 500, path: str = "/api/v1/edge/zone-activity", spool_dir: str = "", max_spool: int = 2000, flush_interval_sec: float = 5.0, autostart: bool = True):
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.url = base + path if base else ""
        self.token = token
        self._site = site_id  # a string, or a function: the site is only known once edged starts the first camera
        self._post = post or self._http_post
        self._queue: List[dict] = []
        self._max = max_queue
        self._spool_dir = spool_dir or ""
        self._max_spool = max(0, int(max_spool))
        self._flush_interval = max(0.05, float(flush_interval_sec))
        self._autostart = bool(autostart)
        self._spool_paths: Dict[int, str] = {}  # id(payload) -> spool file, while queued
        self._seq = 0
        self._lock = threading.Lock()
        self._flush_lock = threading.Lock()
        self._start_lock = threading.Lock()
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        if self._spool_dir:
            self._refill_from_spool()
        if autostart and (self.enabled or self.spool_enabled):
            self.start()

    @property
    def site_id(self) -> str:
        return (self._site() if callable(self._site) else self._site) or ""

    @property
    def enabled(self) -> bool:
        return bool(self.url and self.token and self.site_id)

    @property
    def spool_enabled(self) -> bool:
        return bool(self._spool_dir and self._max_spool > 0)

    @property
    def pending(self) -> int:
        """Payloads queued but not yet acknowledged by edged."""
        with self._lock:
            return len(self._queue)

    # -- spool ----------------------------------------------------------------

    def _spool_files(self) -> List[str]:
        if not self._spool_dir or not os.path.isdir(self._spool_dir):
            return []
        names = [n for n in os.listdir(self._spool_dir) if n.endswith(".json")]
        names.sort()
        return [os.path.join(self._spool_dir, n) for n in names]

    def _spool_write(self, payload: dict) -> None:
        if not self.spool_enabled:
            return
        try:
            os.makedirs(self._spool_dir, exist_ok=True)
            self._seq += 1
            # A millisecond stamp plus a per-process sequence: files sort
            # in submission order, within and across restarts.
            name = f"{int(time.time() * 1000):013d}-{self._seq:06d}.json"
            path = os.path.join(self._spool_dir, name)
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(payload, fh)
            os.replace(tmp, path)  # a crash mid-write never leaves a torn payload
            self._spool_paths[id(payload)] = path
            self._spool_trim()
        except Exception as exc:
            log.error("edge payload for %s could not be spooled: %s", self.url, exc)

    def _spool_trim(self) -> None:
        files = self._spool_files()
        excess = len(files) - self._max_spool
        for path in files[: max(excess, 0)]:
            log.warning("edge reporter spool for %s full (%d): dropping oldest payload file %s",
                        self.url, self._max_spool, os.path.basename(path))
            self._spool_delete_path(path)

    def _spool_delete_path(self, path: str) -> None:
        try:
            os.unlink(path)
        except OSError:
            pass

    def _spool_forget(self, payload: dict) -> None:
        path = self._spool_paths.pop(id(payload), None)
        if path is not None:
            self._spool_delete_path(path)

    def _refill_from_spool(self) -> None:
        """Reload spooled payloads into the queue (oldest first) up to its cap."""
        if not self.spool_enabled:
            return
        with self._lock:
            room = self._max - len(self._queue)
            if room <= 0:
                return
            for path in self._spool_files():
                if room <= 0:
                    break
                try:
                    with open(path, "r", encoding="utf-8") as fh:
                        payload = json.load(fh)
                except Exception as exc:
                    log.warning("edge reporter spool file %s unreadable, skipped: %s", path, exc)
                    continue
                if not isinstance(payload, dict):
                    continue
                self._queue.append(payload)
                self._spool_paths[id(payload)] = path
                room -= 1

    # -- intake -----------------------------------------------------------------

    def _enqueue(self, payload: dict) -> None:
        self._spool_write(payload)
        with self._lock:
            self._queue.append(payload)
            while len(self._queue) > self._max:  # drop the oldest, never grow without bound
                self._spool_forget(self._queue.pop(0))
        if self._autostart and (self.enabled or self.spool_enabled):
            self.start()
        self._wake.set()

    def submit(self, camera_id: str, zone_id: str, intervals: List[dict]) -> None:
        if not intervals or not self.enabled or not zone_id:
            return
        self._enqueue({"site_id": self.site_id, "camera_id": camera_id, "zone_id": zone_id, "intervals": intervals})

    def submit_payload(self, payload: dict) -> None:
        """Queue a ready-made payload (the site id is added here, once it is known)."""
        if not self.enabled:
            return
        # One id per upload, kept while it waits in the queue, so edged can ignore a repeat of a stored one.
        self._enqueue({"site_id": self.site_id, "batch_id": uuid.uuid4().hex, **payload})

    # -- delivery -----------------------------------------------------------------

    def flush(self) -> None:
        """Post queued payloads oldest-first; stop at the first transient failure.

        The failed payload stays at the head (and in the spool) for the
        next pass. A payload edged refuses permanently is dropped — the
        same bytes would be refused forever — and delivery continues
        behind it. Passes serialize, so the background flusher and an
        explicit caller can never post the same payload twice at once.
        """
        with self._flush_lock:
            while True:
                with self._lock:
                    if not self._queue:
                        return
                    item = self._queue[0]
                try:
                    self._post(self.url, self.token, item)
                except Exception as exc:
                    if not is_permanent_rejection(exc):
                        return  # keep it queued; the next pass retries
                    # edged refused this payload itself (4xx): it will never be
                    # accepted, so drop it and log — keeping it at the head
                    # would block every later payload until the queue overflows.
                    log.error("edge payload for %s dropped: edged permanently refused it (%s)", self.url, exc)
                with self._lock:
                    if self._queue and self._queue[0] is item:
                        self._queue.pop(0)
                self._spool_forget(item)

    _http_post = staticmethod(http_post)

    # -- background flusher ---------------------------------------------------------

    def start(self) -> None:
        with self._start_lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop.clear()
            slug = self.url.rsplit("/", 1)[-1] or "zone-activity"
            self._thread = threading.Thread(
                target=self._flusher_loop, daemon=True, name=f"edge-reporter-{slug}"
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
            log.error("edge reporter for %s final flush failed: %s", self.url, exc)

    def _flusher_loop(self) -> None:
        while not self._stop.is_set():
            self._wake.wait(self._flush_interval)
            self._wake.clear()
            if self._stop.is_set():
                break
            try:
                self.flush()
            except Exception as exc:  # the flusher must survive any single failure
                log.error("edge reporter for %s background flush failed: %s", self.url, exc)
