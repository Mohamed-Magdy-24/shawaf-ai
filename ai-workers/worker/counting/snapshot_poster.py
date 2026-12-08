"""Deliver closed production windows to edged: POST /api/v1/edge/production-snapshots.

The counting core (line_counter + reconcile) is pure logic with no I/O; this
module is its one delivery arm. It turns a reconciled
:class:`~worker.counting.reconcile.ProductionSnapshot` plus the window it was
measured over into the exact payload the backend's edge ingestion handler
accepts, and posts it with the worker shared secret.

Contract (backend/internal/presentation/httpapi/production_handlers.go):

- ``Authorization: Bearer <worker token>`` — the same shared secret every
  other edge reporter uses (``WorkerConfig.shared_secret_token``).
- Strict JSON: unknown fields are rejected, so the payload carries exactly
  the DTO's fields — ``site_id``, ``window_start``, ``window_end``,
  ``raw_cakes``, ``raw_rejects``, ``bags``, ``packing_rejects``,
  ``cartons_sealed``, ``sku_mix``, ``bags_per_carton``.
- Re-reporting the same window REPLACES it (the store upserts on
  ``(site_id, window_start, window_end)``), so a retry never double-counts
  and a corrected re-report of a window is safe. Window bounds are formatted
  deterministically (UTC, RFC3339) so the same window always produces the
  same payload.
- Validation: ``site_id`` must be a UUID; ``window_end`` after
  ``window_start`` and at most 31 days later; counts within
  ``[0, 10_000_000]``; at most 128 entries per map; SKU keys non-empty, at
  most 100 chars, no control characters; ``sku_mix`` values within
  ``[0, 10_000_000]``; ``bags_per_carton`` values within ``[1, 100_000]``.
  The payload is checked against the same rules here before queueing, so a
  report the server would reject with a 400 is dropped and logged instead of
  wedging the delivery queue.

Delivery discipline mirrors the worker's other edge reporters
(``ZoneActivityReporter`` in worker/zone_timers.py): a bounded in-memory
queue, drop-oldest when full, FIFO flush, a failed send stays queued and is
retried on the next submit/flush. On top of that, each flush retries the
head item with exponential backoff before giving up for this pass. Nothing
here ever raises into the caller: ingestion trouble is logged, never fatal
to counting.

Identity comes from configuration only: the site id and token from
``WorkerConfig`` (env / env-file backed), the edged HTTP base from
``EDGED_HTTP_ADDR`` — the same sources pipeline.py uses for every other
reporter. Nothing site-specific is hardcoded.
"""

import logging
import os
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Callable, Dict, List, Optional, Union

from worker.counting.reconcile import ProductionSnapshot
from worker.edge_http import http_post, is_permanent_rejection

log = logging.getLogger(__name__)

#: The ingestion path, registered in the backend behind workerAuthMiddleware.
SNAPSHOT_PATH = "/api/v1/edge/production-snapshots"

# The backend's validation bounds (validProductionReport), mirrored so an
# undeliverable report is dropped here instead of retried forever.
MAX_COUNT = 10_000_000
MAX_PER_CARTON = 100_000
MAX_MAP_ENTRIES = 128
MAX_SKU_LEN = 100
MAX_WINDOW = timedelta(days=31)


def format_rfc3339(moment: datetime) -> str:
    """Format an aware datetime as a UTC RFC3339 string (``...Z``).

    Deterministic for a given instant, which is what makes a re-report land
    on the same stored window. Naive datetimes are refused: a window bound
    without a timezone is a caller bug, not a time.
    """
    if moment.tzinfo is None or moment.tzinfo.utcoffset(moment) is None:
        raise ValueError("window bounds must be timezone-aware datetimes")
    return moment.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def build_payload(
    snapshot: ProductionSnapshot,
    site_id: str,
    window_start: datetime,
    window_end: datetime,
) -> dict:
    """The exact JSON body the edge handler decodes — no extra fields."""
    return {
        "site_id": site_id,
        "window_start": format_rfc3339(window_start),
        "window_end": format_rfc3339(window_end),
        "raw_cakes": snapshot.raw_cakes,
        "raw_rejects": snapshot.raw_rejects,
        "bags": snapshot.bags,
        "packing_rejects": snapshot.packing_rejects,
        "cartons_sealed": snapshot.cartons_sealed,
        "sku_mix": dict(snapshot.sku_mix),
        "bags_per_carton": dict(snapshot.bags_per_carton),
    }


def _is_int(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _valid_sku_key(sku: object) -> bool:
    return (
        isinstance(sku, str)
        and 0 < len(sku) <= MAX_SKU_LEN
        and all(ord(ch) >= 0x20 and ord(ch) != 0x7F for ch in sku)
    )


def validate_payload(payload: dict) -> Optional[str]:
    """Mirror of the backend's validProductionReport.

    Returns None when the payload would be accepted, else the reason it
    would be rejected — the caller drops and logs instead of queueing a
    report that can only ever earn a 400.
    """
    try:
        uuid.UUID(str(payload.get("site_id", "")))
    except (ValueError, AttributeError, TypeError):
        return "site_id is not a UUID"
    try:
        start = datetime.fromisoformat(str(payload["window_start"]).replace("Z", "+00:00"))
        end = datetime.fromisoformat(str(payload["window_end"]).replace("Z", "+00:00"))
    except (KeyError, ValueError):
        return "window bounds are not RFC3339 timestamps"
    if end <= start:
        return "window_end is not after window_start"
    if end - start > MAX_WINDOW:
        return "window is longer than 31 days"
    for name in ("raw_cakes", "raw_rejects", "bags", "packing_rejects", "cartons_sealed"):
        value = payload.get(name)
        if not _is_int(value) or value < 0 or value > MAX_COUNT:
            return f"{name} must be an int within [0, {MAX_COUNT}]"
    for name, low, high in (
        ("sku_mix", 0, MAX_COUNT),
        ("bags_per_carton", 1, MAX_PER_CARTON),
    ):
        table = payload.get(name)
        if not isinstance(table, dict):
            return f"{name} must be an object"
        if len(table) > MAX_MAP_ENTRIES:
            return f"{name} has more than {MAX_MAP_ENTRIES} entries"
        for sku, value in table.items():
            if not _valid_sku_key(sku):
                return f"{name} has an invalid SKU key: {sku!r}"
            if not _is_int(value) or value < low or value > high:
                return f"{name}[{sku!r}] must be an int within [{low}, {high}]"
    return None


class ProductionSnapshotPoster:
    """Queues closed production windows and posts them to edged.

    ``site_id`` may be a string or a zero-arg callable returning one — the
    site is only known once edged starts the first camera, the same reason
    ``ZoneActivityReporter`` accepts a callable. ``post`` is injectable for
    tests; in production it is ``worker.edge_http.http_post``, the worker's
    one HTTP arm (scheme-checked, bearer-authenticated).
    """

    def __init__(
        self,
        base_url: str,
        token: str,
        site_id: Union[str, Callable[[], str]],
        post=None,
        max_queue: int = 48,
        attempts: int = 3,
        backoff_base_sec: float = 0.25,
        backoff_cap_sec: float = 30.0,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.url = base + SNAPSHOT_PATH if base else ""
        self.token = token
        self._site = site_id
        self._post = post or self._http_post
        self._max = max_queue
        self._attempts = max(1, int(attempts))
        self._backoff_base = float(backoff_base_sec)
        self._backoff_cap = float(backoff_cap_sec)
        self._sleep = sleep
        self._queue: List[dict] = []
        self._lock = threading.Lock()

    # -- identity / state ---------------------------------------------------

    @property
    def site_id(self) -> str:
        try:
            return (self._site() if callable(self._site) else self._site) or ""
        except Exception:
            return ""

    @property
    def enabled(self) -> bool:
        return bool(self.url and self.token and self.site_id)

    @property
    def pending(self) -> int:
        """Windows queued but not yet acknowledged by edged."""
        with self._lock:
            return len(self._queue)

    # -- delivery -----------------------------------------------------------

    def submit(
        self,
        snapshot: ProductionSnapshot,
        window_start: datetime,
        window_end: datetime,
    ) -> bool:
        """Queue one closed window for delivery. Never raises.

        Returns True when the window was accepted into the queue (delivery
        is then retried until edged acknowledges it or the queue overflows).
        Returns False — with the reason logged — when the poster is not
        configured or the report violates the backend's validation rules.
        """
        if not self.enabled:
            log.debug("production snapshot dropped: poster not configured")
            return False
        try:
            payload = build_payload(snapshot, self.site_id, window_start, window_end)
        except Exception as exc:
            log.error("production snapshot dropped: cannot build payload: %s", exc)
            return False
        problem = validate_payload(payload)
        if problem is not None:
            log.error("production snapshot dropped: %s", problem)
            return False
        with self._lock:
            self._queue.append(payload)
            del self._queue[: max(len(self._queue) - self._max, 0)]  # drop the oldest, never grow without bound
        self.flush()
        return True

    def flush(self) -> None:
        """Post queued windows oldest-first; stop at the first failure.

        The failed window stays at the head of the queue and is retried on
        the next submit/flush — and because the store replaces a re-reported
        window, a retry that actually landed server-side is harmless.
        """
        while True:
            with self._lock:
                if not self._queue:
                    return
                item = self._queue[0]
            if not self._deliver(item):
                return
            with self._lock:
                if self._queue and self._queue[0] is item:
                    self._queue.pop(0)

    def _deliver(self, payload: dict) -> bool:
        delay = self._backoff_base
        for attempt in range(self._attempts):
            try:
                self._post(self.url, self.token, payload)
                return True
            except Exception as exc:
                if is_permanent_rejection(exc):
                    # edged refused this payload itself (4xx): a rotated
                    # token, a tightened validation rule. The same bytes
                    # will never be accepted, so the window is dropped and
                    # logged — keeping it at the head would wedge every
                    # later window behind it until the queue overflows.
                    log.error(
                        "production snapshot for window %s..%s dropped: edged permanently refused it (%s)",
                        payload.get("window_start"),
                        payload.get("window_end"),
                        exc,
                    )
                    return True
                if attempt + 1 >= self._attempts:
                    log.warning(
                        "production snapshot for window %s..%s not delivered "
                        "(%d attempts, last error: %s); kept queued",
                        payload.get("window_start"),
                        payload.get("window_end"),
                        self._attempts,
                        exc,
                    )
                    return False
                self._sleep(min(delay, self._backoff_cap))
                delay *= 2
        return False

    _http_post = staticmethod(http_post)


def poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> ProductionSnapshotPoster:
    """Build a poster from a WorkerConfig — the pipeline's one-line wiring.

    The HTTP base comes from ``EDGED_HTTP_ADDR`` (or ``base_url`` when a
    caller already resolved it), the token and site id from the config, so
    the poster is configured exactly like every other edge reporter.
    """
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    return ProductionSnapshotPoster(
        base,
        config.shared_secret_token,
        lambda: config.site_id,
        **kwargs,
    )
