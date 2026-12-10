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

Delivery runs on :class:`worker.spool_poster.SpoolPoster`, the worker's
shared spool-first transport: submit() validates, spools the window to
disk and queues it, then wakes a background flusher — it never posts
inline. This poster originally flushed synchronously inside submit(),
with three attempts and backoff sleeps, on the frame path that closes
the window: the security pass (PR #33) measured that stall at ~15.75 s
against a dead edged. Custody is now durable (a ``production-spool``
directory beside the evidence snapshots, unless configured otherwise),
a re-submit of a window that is still queued replaces the queued copy
(the store upserts by window, so the newest figures are the truth), and
nothing here ever raises into the caller: ingestion trouble is logged,
never fatal to counting.

Identity comes from configuration only: the site id and token from
``WorkerConfig`` (env / env-file backed), the edged HTTP base from
``EDGED_HTTP_ADDR`` — the same sources pipeline.py uses for every other
reporter. Nothing site-specific is hardcoded.
"""

import logging
import os
import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Callable, NamedTuple, Optional, Union

from worker.counting.reconcile import ProductionSnapshot
from worker.spool_poster import SpoolPoster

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


class _WindowReport(NamedTuple):
    """One closed window as the poster receives it (the spool record)."""

    snapshot: ProductionSnapshot
    window_start: datetime
    window_end: datetime


def _compact(stamp: str) -> str:
    """An RFC3339 stamp with the filename-hostile characters stripped."""
    return stamp.replace(":", "").replace("-", "")


class ProductionSnapshotPoster(SpoolPoster):
    """Queues closed production windows and posts them to edged.

    ``site_id`` may be a string or a zero-arg callable returning one — the
    site is only known once edged starts the first camera, the same reason
    ``ZoneActivityReporter`` accepts a callable. ``post`` is injectable for
    tests; in production it is ``worker.edge_http.http_post``, the worker's
    one HTTP arm (scheme-checked, bearer-authenticated).

    Delivery is the shared spool discipline (see worker/spool_poster.py):
    submit() takes durable custody and returns; a background flusher
    delivers. A window's identity is its (window_start, window_end) pair,
    and re-submitting a window that is still queued replaces the queued
    copy — the backend upserts on the same identity, so the newest
    figures are the truth on both sides.
    """

    path = SNAPSHOT_PATH
    kind = "production snapshot"
    on_duplicate = "replace"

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
        spool_dir: str = "",
        max_spool: int = 2000,
        flush_interval_sec: float = 5.0,
        autostart: bool = True,
    ) -> None:
        super().__init__(
            base_url,
            token,
            site_id,
            spool_dir=spool_dir,
            post=post,
            max_queue=max_queue,
            max_spool=max_spool,
            attempts=attempts,
            backoff_base_sec=backoff_base_sec,
            backoff_cap_sec=backoff_cap_sec,
            flush_interval_sec=flush_interval_sec,
            sleep=sleep,
            autostart=autostart,
        )

    # -- spool hooks ------------------------------------------------------

    def _build_payload(self, record: _WindowReport, site_id: str) -> dict:
        return build_payload(record.snapshot, site_id, record.window_start, record.window_end)

    def _validate_payload(self, payload: dict) -> Optional[str]:
        return validate_payload(payload)

    def _payload_key(self, payload: dict) -> str:
        # The window identity, filename-safe; spool files therefore sort
        # chronologically by window start with no separate stamp.
        return f"{_compact(str(payload.get('window_start', '')))}..{_compact(str(payload.get('window_end', '')))}"

    # -- intake -------------------------------------------------------------

    def submit(
        self,
        snapshot: ProductionSnapshot,
        window_start: datetime,
        window_end: datetime,
    ) -> bool:
        """Queue one closed window for delivery. Never raises, never posts.

        Returns True when the window was accepted into custody (delivery
        is then retried by the background flusher until edged
        acknowledges it or the bounded queue/spool overflows). Returns
        False — with the reason logged — when the poster is not
        configured or the report violates the backend's validation rules.
        """
        return super().submit(_WindowReport(snapshot, window_start, window_end))


def poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> ProductionSnapshotPoster:
    """Build a poster from a WorkerConfig — the pipeline's one-line wiring.

    The HTTP base comes from ``EDGED_HTTP_ADDR`` (or ``base_url`` when a
    caller already resolved it), the token and site id from the config,
    and the spool directory from ``production_spool_dir`` — defaulting
    to a ``production-spool`` directory beside the evidence snapshots,
    so the outbox lives with the worker's other durable state.
    """
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    spool_dir = kwargs.pop("spool_dir", None)
    if spool_dir is None:
        spool_dir = getattr(config, "production_spool_dir", "") or ""
        if not spool_dir:
            snapshots = getattr(config, "snapshot_base_dir", "")
            if snapshots:
                spool_dir = os.path.join(os.path.dirname(os.path.abspath(snapshots)), "production-spool")
    max_spool = kwargs.pop("max_spool", None)
    if max_spool is None:
        max_spool = int(getattr(config, "production_spool_max_items", 2000))
    return ProductionSnapshotPoster(
        base,
        config.shared_secret_token,
        lambda: config.site_id,
        spool_dir=spool_dir,
        max_spool=max_spool,
        **kwargs,
    )
