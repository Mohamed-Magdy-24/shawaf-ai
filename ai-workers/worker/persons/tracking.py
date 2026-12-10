"""Backend relay for designated-person tracking.

The operator designates one person (or one unnamed cluster) to
follow from the app; the backend persists the designation
(migration 00039) and serves it on the worker-token edge channel.
This module is the worker side of that relay:

* :class:`TrackDesignationSync` polls
  ``GET /api/v1/edge/track-designations`` — the site's single live
  designation, version-gated exactly like the person-registry
  document — and applies it to the swarm coordinator: designate when
  the served designation changes (or when the coordinator lost its
  copy, e.g. after a local expiry), clear when the document goes
  empty. A failed fetch keeps the last applied state; nothing here
  ever raises into the pipeline.

* Sightings flow the other way. The coordinator invokes its
  position-update callbacks for every sighting of the designated
  identity (camera, event time, floor position, PTZ capability — see
  ``worker.swarm.designation``); the relay converts each update to a
  :class:`TrackSighting` and hands it to a durable
  :class:`~worker.persons.poster.TrackSightingPoster`, so the
  operator's track view is served from the backend and survives
  worker restarts. The coordinator's own update buffer is drained
  after each callback so it cannot accumulate when this relay is
  its only consumer.

The in-process coordinator API (``Coordinator.designate`` /
``clear_designation``) stays the local seam — the relay drives it;
tests and tooling can still designate directly. A designation the
relay applies carries the BACKEND's designation id, so the
PositionUpdates the coordinator emits — and the sightings posted
back — key on the same identity the operator's session uses.
"""

from __future__ import annotations

import logging
import os
import threading
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Callable, Optional, Tuple

from worker.persons.poster import TrackSightingPoster, track_sighting_poster_from_config
from worker.swarm.designation import PositionUpdate, TrackDesignation

log = logging.getLogger(__name__)

#: Edge relay path, registered in the backend behind
#: ``workerAuthMiddleware`` next to the person-registry document.
DESIGNATIONS_PATH = "/api/v1/edge/track-designations"


@dataclass(frozen=True)
class TrackSighting:
    """One sighting of the designated identity, bound for edged.

    ``observed_at`` is a timezone-aware datetime (the coordinator's
    event-clock epoch seconds, converted at this boundary — the
    persons posters speak RFC3339). ``person_id`` is the registry
    UUID the coordinator works with, or None when the designated
    cluster has not been attributed to an enrolled person.
    """

    designation_id: str
    global_id: str
    camera_id: str
    observed_at: datetime
    floor_position: Optional[Tuple[float, float]] = None
    ptz_capable: bool = False
    person_id: Optional[str] = None


def parse_designations_document(document: object, site_id: str):
    """Parse the edge designations document.

    Returns ``(entry, version)`` — the live designation entry as a
    dict, or None when no designation is live — or None when the
    document must be refused (not a document for this site, or
    malformed). Mirrors :func:`worker.persons.registry.parse_registry_document`.
    """
    if not isinstance(document, dict):
        return None
    if site_id and document.get("site_id") != site_id:
        return None
    entries = document.get("designations")
    if entries is None:
        entries = []
    if not isinstance(entries, list):
        return None
    entry = entries[0] if entries else None
    if entry is not None and not isinstance(entry, dict):
        return None
    return entry, document.get("version")


class TrackDesignationSync:
    """Keeps the coordinator's designation synced with edged.

    ``fetch`` is a zero-arg callable returning the designations
    document (injectable for tests; in production an ``http_get``
    against edged, built by :func:`track_relay_from_config`). The
    poll loop is a daemon thread started explicitly;
    :meth:`notify_changed` wakes it for an immediate re-sync.
    """

    def __init__(
        self,
        coordinator: Any,
        fetch: Callable[[], object],
        poster: TrackSightingPoster,
        poll_sec: float = 15.0,
        site_id: str = "",
    ) -> None:
        if float(poll_sec) <= 0:
            raise ValueError(f"poll_sec must be positive, got {poll_sec!r}")
        self._coordinator = coordinator
        self._fetch = fetch
        self.poster = poster
        self._poll_sec = float(poll_sec)
        self._site_id = site_id
        self._version: Optional[str] = None
        self._applied_id: Optional[str] = None
        self._lock = threading.Lock()
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None
        coordinator.on_position_update.append(self._on_position_update)

    # ------------------------------------------------------------- sync

    def sync_once(self) -> bool:
        """Fetch and apply one document. True when the applied state changed.

        Never raises: a transport failure or a refused document
        leaves the coordinator's designation exactly as it was.
        """
        try:
            document = self._fetch()
        except Exception as exc:
            log.warning("track designation sync failed (keeping current designation): %s", exc)
            return False
        parsed = parse_designations_document(document, self._site_id)
        if parsed is None:
            return False
        entry, version = parsed
        if version and version == self._version:
            return False
        self._version = version
        return self._apply(entry)

    def _apply(self, entry: Optional[dict]) -> bool:
        try:
            if entry is None:
                with self._lock:
                    applied = self._applied_id
                    self._applied_id = None
                if applied is None:
                    return False
                self._coordinator.clear_designation()
                log.info("track designation cleared (operator stopped tracking)")
                return True
            designation_id = str(entry.get("designation_id") or "")
            if not designation_id:
                log.warning("track designation document entry without an id; ignored")
                return False
            with self._lock:
                already = self._applied_id == designation_id
                self._applied_id = designation_id
            if already and self._coordinator.designation is not None:
                return False
            expires_at = entry.get("expires_at")
            self._coordinator.designate(
                TrackDesignation(
                    designation_id=designation_id,
                    person_id=entry.get("person_id") or None,
                    global_id=entry.get("global_id") or None,
                    designated_at=float(entry.get("designated_at") or 0.0),
                    expires_at=float(expires_at) if expires_at is not None else None,
                )
            )
            log.info("track designation applied: %s", designation_id)
            return True
        except Exception as exc:
            log.warning("applying a track designation failed: %s", exc)
            return False

    # --------------------------------------------------------- sightings

    def _on_position_update(self, update: PositionUpdate) -> None:
        """Coordinator callback: hand the sighting to the poster.

        Runs on the ingest path, so it stays cheap (the poster only
        validates, spools and queues) and never raises. The
        coordinator appends the update to its own buffer before
        invoking callbacks; drain it so the buffer cannot accumulate
        when this relay is the only consumer.
        """
        try:
            self.poster.submit(
                TrackSighting(
                    designation_id=update.designation_id,
                    global_id=update.global_id,
                    camera_id=update.camera_id,
                    observed_at=datetime.fromtimestamp(update.observed_at, tz=timezone.utc),
                    floor_position=update.floor_position,
                    ptz_capable=bool(update.ptz_capable),
                    person_id=update.person_id,
                )
            )
        except Exception as exc:
            log.warning("track sighting submit failed: %s", exc)
        try:
            self._coordinator.take_position_updates()
        except Exception:
            pass

    # ------------------------------------------------------------ polling

    def notify_changed(self) -> None:
        """Change notification: wake the poll loop for an immediate sync."""
        self._wake.set()

    def start(self) -> None:
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, daemon=True, name="track-designation-sync")
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._thread = None
        try:
            self.poster.stop()
        except Exception as exc:
            log.error("track sighting poster stop failed: %s", exc)

    def _loop(self) -> None:
        while not self._stop.is_set():
            self.sync_once()
            self._wake.wait(self._poll_sec)
            self._wake.clear()


def track_relay_from_config(
    config: Any,
    *,
    coordinator: Any,
    fetch: Optional[Callable[[], object]] = None,
    poster: Optional[TrackSightingPoster] = None,
) -> Optional[TrackDesignationSync]:
    """Build the relay from a WorkerConfig, or None when it cannot run.

    Mirrors :func:`worker.persons.registry.registry_cache_from_config`:
    None unless PERSONS_ENABLED is set, and None without a swarm
    coordinator for designations to land on. The fetch targets
    ``EDGED_HTTP_ADDR`` + :data:`DESIGNATIONS_PATH` with the worker's
    shared-secret token via ``worker.edge_http.http_get``; with no
    edged address the relay still exists — every sync simply fails
    soft — so the wiring shape never depends on deployment order.
    """
    if not getattr(config, "persons_enabled", False):
        return None
    if coordinator is None:
        return None
    if poster is None:
        poster = track_sighting_poster_from_config(config)
    if fetch is None:
        base = (os.getenv("EDGED_HTTP_ADDR", "") or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        url = base + DESIGNATIONS_PATH if base else ""
        site_id = getattr(config, "site_id", "") or ""
        if url and site_id:
            url = url + "?site_id=" + site_id
        token = config.shared_secret_token

        def fetch() -> object:  # noqa: F811 - the production fetch
            if not url:
                raise RuntimeError("EDGED_HTTP_ADDR is not configured")
            from worker.edge_http import http_get

            return http_get(url, token)

    return TrackDesignationSync(
        coordinator,
        fetch,
        poster,
        poll_sec=float(getattr(config, "persons_track_poll_sec", 15.0)),
        site_id=getattr(config, "site_id", "") or "",
    )
