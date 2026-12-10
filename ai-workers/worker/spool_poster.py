"""Spool-first delivery to edged, shared by the worker's edge reporters.

Why this module exists: the security pass (PR #33) documented that a
synchronous flush inside the frame loop can stall a camera pipeline for
seconds — the production snapshot poster retried a dead edged three
times with backoff sleeps on the window-close path (a measured worst
case of ~15.75 s: three 5 s HTTP timeouts plus the backoff), the
learning review poster flushed inline on every submitted item, and the
zone activity reporter posted synchronously on every submit. The
persons posters (worker/persons/poster.py) were built with the
correction already applied — submit() never posts — and this module
generalizes that implementation so every frame-path reporter shares
one custody discipline instead of re-deriving it:

- **spool first** — every accepted record is written to a durable
  spool (one JSON file per record) before it is queued; only an
  acknowledged record's file is deleted, so a crash or restart loses
  nothing that was accepted;
- **background delivery** — :meth:`SpoolPoster.submit` validates,
  spools and queues, then wakes a background flusher thread. It never
  touches the network, so a dead or slow edged cannot stall the frame
  loop; delivery happens on the flusher thread, on explicit
  :meth:`SpoolPoster.flush` calls (shutdown, tests), and across
  restarts via the spool;
- **bounded everything** — the in-memory queue and the on-disk spool
  are both capped, oldest dropped first and logged, so an unreachable
  edged can never grow memory or disk without bound;
- **permanent refusals drop** — a payload edged refuses with a 4xx
  other than 429 (``worker.edge_http.is_permanent_rejection``) is
  dropped and logged instead of wedging the queue behind it; transient
  failures keep the record at the head, spooled, for the next pass.

A subclass supplies four hooks: :meth:`SpoolPoster._build_payload`
(the record -> wire dict step), :meth:`SpoolPoster._validate_payload`
(the backend's constraints, mirrored so an undeliverable record is
dropped at the source), :meth:`SpoolPoster._payload_key` (the record's
stable identity, used for queue dedupe and the spool filename — it
must be non-empty and filename-safe) and
:meth:`SpoolPoster._spool_stamp` (a sortable filename prefix, usually
the record's timestamp with ``:`` and ``-`` stripped, so spool files
sort oldest-first). Two policy attributes tune custody:
``queue_while_disabled`` (whether a spooled-but-unconfigured poster
also holds records in the memory queue — the learning poster opts out,
keeping disabled custody spool-only) and ``on_duplicate`` (``"skip"``
keeps the first queued copy of a key; ``"replace"`` swaps in the
newest payload, for reporters whose backend upserts by key).

The persons posters keep their own copy of this discipline in
worker/persons/poster.py — they are the reference implementation this
base was generalized from, they are not broken, and re-basing merged,
working code for purity's sake was judged risk without gain; the
drift poster (worker/learning/drift.py, staged with the learning
loop) implements the same discipline standalone for the same reason.
New reporters should build on this base.

Nothing here raises into a caller: a reporter annotates the frame
loop's work and must never be able to stop it.
"""

import json
import logging
import os
import threading
import time
from typing import Callable, List, Optional, Union

log = logging.getLogger(__name__)

#: How often the background flusher re-checks a queue whose head failed.
DEFAULT_FLUSH_INTERVAL_SEC = 5.0


class SpoolPoster:
    """Spool + queue + background delivery for one record kind.

    ``site_id`` may be a string or a zero-arg callable (the site is only
    known once edged starts the first camera — the reason every edge
    reporter accepts a callable). ``post`` is injectable for tests; in
    production it is ``worker.edge_http.http_post`` (imported lazily).
    """

    #: Edge ingestion path, appended to the edged HTTP base.
    path = ""
    #: Human-readable record name for logs and the flusher thread name.
    kind = "record"
    #: When False, a poster that cannot deliver yet (no address / token
    #: / site) takes custody in the spool only and does not queue.
    queue_while_disabled = True
    #: What a re-submit of an already-queued key does: "skip" keeps the
    #: first copy, "replace" swaps in the newest payload.
    on_duplicate = "skip"

    def _build_payload(self, record, site_id: str) -> dict:
        raise NotImplementedError

    def _validate_payload(self, payload: dict) -> Optional[str]:
        return None

    def _payload_key(self, payload: dict) -> str:
        return str(payload.get("id") or "")

    def _spool_stamp(self, payload: dict) -> str:
        return ""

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
        self._autostart = bool(autostart)
        self._queue: List[dict] = []
        self._queued_ids: set = set()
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
        """Records currently in the in-memory delivery queue."""
        with self._lock:
            return len(self._queue)

    @property
    def spooled(self) -> int:
        """Record files currently held in the spool (best effort)."""
        try:
            return len(self._spool_files())
        except Exception:
            return 0

    # -- spool ----------------------------------------------------------------

    def _spool_files(self) -> List[str]:
        """Spool file paths, oldest first (names sort by stamp, then key)."""
        if not self._spool_dir or not os.path.isdir(self._spool_dir):
            return []
        names = [n for n in os.listdir(self._spool_dir) if n.endswith(".json")]
        names.sort()
        return [os.path.join(self._spool_dir, n) for n in names]

    def _spool_path_for(self, payload: dict) -> str:
        stamp = self._spool_stamp(payload)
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
        """Load spooled records into the queue (oldest first) up to its cap.

        Called at startup and whenever the queue drains, so the spool —
        not memory — is the real backlog. Corrupt files are logged and
        left in place (never silently destroyed), but not queued.
        """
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
                if self._validate_payload(payload) is not None:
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
            payload = self._build_payload(record, self.site_id)
        except Exception as exc:
            log.error("%s dropped: cannot build payload: %s", self.kind, exc)
            return False
        problem = self._validate_payload(payload)
        if problem is not None:
            log.error("%s dropped: %s", self.kind, problem)
            return False
        spooled = self._spool_write(payload)
        if not self.enabled:
            if not spooled:
                log.debug("%s dropped: poster not configured and no spool", self.kind)
                return False
            if not self.queue_while_disabled:
                return True
        key = self._payload_key(payload)
        with self._lock:
            if key in self._queued_ids:
                if self.on_duplicate == "replace":
                    for index, queued in enumerate(self._queue):
                        if self._payload_key(queued) == key:
                            self._queue[index] = payload
                            break
            else:
                self._queue.append(payload)
                self._queued_ids.add(key)
                while len(self._queue) > self._max_queue:  # drop the oldest, never grow without bound
                    dropped = self._queue.pop(0)
                    self._queued_ids.discard(self._payload_key(dropped))
                    self._spool_delete(dropped)
        if self._autostart and (self.enabled or self.spool_enabled):
            # Lazy start: a poster constructed before its site was known
            # (disabled, unspooled — nothing to autostart) still gets a
            # flusher once it can actually deliver.
            self.start()
        self._wake.set()
        return True

    # -- delivery -----------------------------------------------------------------

    def flush(self) -> None:
        """Post queued records oldest-first; stop at the first transient failure.

        The failed record stays at the head (and in the spool) for the
        next attempt. A record edged refuses permanently is dropped —
        the same bytes would be refused forever — and delivery continues
        behind it. Safe to call concurrently: passes serialize, and a
        record is only ever removed by the pass that delivered it.
        """
        if not self.enabled:
            return
        with self._flush_lock:
            while True:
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
                self._refill_from_spool()
                with self._lock:
                    if not self._queue:
                        return
                # The refill loaded more; deliver those too.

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
        with self._start_lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop.clear()
            self._thread = threading.Thread(
                target=self._flusher_loop, daemon=True, name=f"{self.kind}-poster"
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
