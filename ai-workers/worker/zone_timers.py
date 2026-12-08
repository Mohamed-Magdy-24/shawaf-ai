"""Per-zone occupancy timers: how long a zone has been occupied or empty, and how long each person stays.

Pure logic with no I/O, so it can be tested with a fake clock. It works at zone level: the numbers describe
the place and the people currently in it by track number, never a named person's activity history.
"""
import logging
import threading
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
    """Sends occupancy intervals to the server (edged) in the background. A failed send is retried later."""

    def __init__(self, base_url: str, token: str, site_id: str, post=None, max_queue: int = 500, path: str = "/api/v1/edge/zone-activity"):
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.url = base + path if base else ""
        self.token = token
        self._site = site_id  # a string, or a function: the site is only known once edged starts the first camera
        self._post = post or self._http_post
        self._queue: List[dict] = []
        self._max = max_queue
        self._lock = threading.Lock()

    @property
    def site_id(self) -> str:
        return (self._site() if callable(self._site) else self._site) or ""

    @property
    def enabled(self) -> bool:
        return bool(self.url and self.token and self.site_id)

    def submit(self, camera_id: str, zone_id: str, intervals: List[dict]) -> None:
        if not intervals or not self.enabled or not zone_id:
            return
        with self._lock:
            self._queue.append({"site_id": self.site_id, "camera_id": camera_id, "zone_id": zone_id, "intervals": intervals})
            del self._queue[: max(len(self._queue) - self._max, 0)]  # drop the oldest, never grow without bound
        self.flush()

    def submit_payload(self, payload: dict) -> None:
        """Queue a ready-made payload (the site id is added here, once it is known)."""
        if not self.enabled:
            return
        with self._lock:
            # One id per upload, kept while it waits in the queue, so edged can ignore a repeat of a stored one.
            self._queue.append({"site_id": self.site_id, "batch_id": uuid.uuid4().hex, **payload})
            del self._queue[: max(len(self._queue) - self._max, 0)]
        self.flush()

    def flush(self) -> None:
        while True:
            with self._lock:
                if not self._queue:
                    return
                item = self._queue[0]
            try:
                self._post(self.url, self.token, item)
            except Exception as exc:
                if not is_permanent_rejection(exc):
                    return  # keep it queued; the next submit retries
                # edged refused this payload itself (4xx): it will never be
                # accepted, so drop it and log — keeping it at the head
                # would block every later payload until the queue overflows.
                log.error("edge payload for %s dropped: edged permanently refused it (%s)", self.url, exc)
            with self._lock:
                if self._queue and self._queue[0] is item:
                    self._queue.pop(0)

    _http_post = staticmethod(http_post)

