"""The floor-plan sync: keeps the worker's plan current with edged.

One :class:`FloorPlanStore` per worker holds the current
:class:`~worker.zones_sync.plan.FloorPlan` — an immutable snapshot the
camera pipelines read per sampled frame. A :class:`ZonesSyncCache`
polls edged, and a fetched document set replaces the held plan only
when its content hash differs (the routes serve no version or ETag of
their own; see plan.py). The swap is atomic: pipelines always see one
whole plan or the previous one, never a half-applied edit.

Failure discipline, mirroring ``worker.persons.registry``: a sync that
fails — transport error, malformed envelope, a calibration naming the
wrong camera, a document naming a different site — keeps the last
good plan untouched. A bad fetch must never wipe the zones the agent
is already enforcing, and must never import another site's floor.

Fetch contract (the zones v2 edge twin, PR #47 — one combined
document, field-for-field the ``worker.zones_v2`` shapes; see
zone_v2_edge.go)::

    GET /api/v1/edge/zones-v2?site_id={site_id}
        -> {"site_id": ..., "version": ...,
            "zones": {"zones": [floorZoneJSON, ...]},
            "doors": {"doors": [floorDoorJSON, ...]},
            "calibrations": {"<camera_id>": {"calibration":
                calibrationOut | null}}}

The twin sits behind ``workerAuthMiddleware`` and serves the same
``zoneOut`` / ``doorOut`` / ``calibrationOut`` envelopes as the
operator routes (which reject the worker token with 403 by design —
the ORDER 2/3 hardening in middleware.go scopes the service token to
``/api/v1/edge/*``). One fetch instead of three also means a sync can
never mix a zones edit with the doors from before it: the plan is
served, and applied, atomically. The fetch callable stays injectable
for tests, and every failure still fails soft: the store keeps the
last good plan, and with no plan no camera activates zones v2 — the
legacy zone path is untouched.
"""

import logging
import os
import threading
from typing import Callable, List, Optional
from urllib.parse import quote

from worker.zones_sync.plan import FloorPlan, build_plan

log = logging.getLogger(__name__)

#: The zones v2 edge twin route, relative to edged's base URL. The
#: twin enumerates the site's cameras server-side, so the fetch needs
#: nothing but the site id.
ZONES_EDGE_PATH = "/api/v1/edge/zones-v2"


class FloorPlanStore:
    """The worker's current floor plan. Thread-safe atomic swaps."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._plan: Optional[FloorPlan] = None

    def current(self) -> Optional[FloorPlan]:
        with self._lock:
            return self._plan

    @property
    def version(self) -> str:
        with self._lock:
            return self._plan.version if self._plan is not None else ""

    def swap(self, plan: FloorPlan) -> bool:
        """Replace the held plan. False when it is the version already held."""
        with self._lock:
            if self._plan is not None and self._plan.version == plan.version:
                return False
            self._plan = plan
            return True


class ZonesSyncCache:
    """Keeps a :class:`FloorPlanStore` synced with edged.

    ``fetch`` is a zero-arg callable returning the combined document
    (injectable for tests; in production it is one ``http_get`` call
    against the edge twin, built by :func:`zones_cache_from_config`).
    The poll loop is a daemon thread started explicitly;
    :meth:`notify_changed` wakes it for an immediate re-sync.
    ``on_swap`` (optional) runs after each applied plan — the
    supervisor uses it to hand dwell-kind doors to the dwell tracker.
    """

    def __init__(
        self,
        store: FloorPlanStore,
        fetch: Callable[[], object],
        poll_sec: float = 60.0,
        site_id: str = "",
        on_swap: Optional[Callable[[FloorPlan], None]] = None,
    ) -> None:
        if float(poll_sec) <= 0:
            raise ValueError(f"poll_sec must be positive, got {poll_sec!r}")
        self._store = store
        self._fetch = fetch
        self._poll_sec = float(poll_sec)
        self._site_id = site_id
        self._on_swap = on_swap
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None

    @property
    def store(self) -> FloorPlanStore:
        return self._store

    def sync_once(self) -> bool:
        """Fetch and apply one document set. True when the plan changed.

        Never raises: a transport failure or a refused document set
        leaves the held plan exactly as it was.
        """
        try:
            documents = self._fetch()
        except Exception as exc:
            log.warning("floor plan sync failed (keeping current plan): %s", exc)
            return False
        if isinstance(documents, dict) and self._site_id:
            served_site = documents.get("site_id")
            if served_site is not None and str(served_site) != self._site_id:
                log.warning(
                    "floor plan sync refused: document is for site %s, this worker serves %s",
                    served_site, self._site_id,
                )
                return False
        plan = build_plan(documents)
        if plan is None:
            return False
        if not self._store.swap(plan):
            return False
        log.info(
            "floor plan synced: %d zones, %d doors, %d calibrations (version %s)",
            len(plan.zones), len(plan.doors), len(plan.calibrations), plan.version[:12],
        )
        if self._on_swap is not None:
            try:
                self._on_swap(plan)
            except Exception as exc:
                log.error("floor plan swap callback failed: %s", exc)
        return True

    def notify_changed(self) -> None:
        """Change notification: wake the poll loop for an immediate sync."""
        self._wake.set()

    def start(self) -> None:
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, daemon=True, name="zones-sync")
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._thread = None

    def _loop(self) -> None:
        while not self._stop.is_set():
            self.sync_once()
            self._wake.wait(self._poll_sec)
            self._wake.clear()


def zones_cache_from_config(
    config,
    store: Optional[FloorPlanStore] = None,
    camera_ids: Optional[Callable[[], List[str]]] = None,
    fetch: Optional[Callable[[], object]] = None,
    on_swap: Optional[Callable[[FloorPlan], None]] = None,
) -> Optional[ZonesSyncCache]:
    """Build the sync cache from a WorkerConfig, or None when zones v2 is off.

    The production fetch is a single GET of the zones v2 edge twin
    (``GET /api/v1/edge/zones-v2?site_id=...``) against
    ``EDGED_HTTP_ADDR``, with the worker's shared-secret token, via
    ``worker.edge_http.http_get`` (imported lazily). The twin serves
    the combined document — zones, doors and every registered
    camera's calibration — so ``camera_ids`` is accepted for the
    supervisor's call shape but no longer consulted: the site's
    cameras are enumerated server-side. With no edged address or no
    site id the cache still exists — every sync simply fails soft
    and the store stays empty — so the wiring shape never depends on
    deployment order.
    """
    if not getattr(config, "zones_v2_enabled", False):
        return None
    if store is None:
        store = FloorPlanStore()
    if fetch is None:
        base = (os.getenv("EDGED_HTTP_ADDR", "") or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        site_id = getattr(config, "site_id", "") or ""
        token = config.shared_secret_token

        def fetch() -> object:  # noqa: F811 - the production fetch
            if not base:
                raise RuntimeError("EDGED_HTTP_ADDR is not configured")
            if not site_id:
                raise RuntimeError("worker has no site id to sync a floor plan for")
            from worker.edge_http import http_get

            return http_get(
                f"{base}{ZONES_EDGE_PATH}?site_id={quote(site_id, safe='')}", token)

    return ZonesSyncCache(
        store,
        fetch,
        poll_sec=float(getattr(config, "zones_sync_poll_sec", 60.0)),
        site_id=getattr(config, "site_id", "") or "",
        on_swap=on_swap,
    )
