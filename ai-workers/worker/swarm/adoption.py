"""Live adoption of the swarm coordinator: the pipeline-facing bridge.

The coordinator (worker/swarm/coordinator.py) knows nothing about
frames, detectors or trackers; this module is the one place that does.
It translates the live pipeline's finished observations into swarm
envelopes, and the coordinator's canonical counts back into the
production snapshot the worker already posts:

- **Sightings.** When a camera's people tracker first shows a track
  (and again when a track id is recycled after the track vanished —
  the bridge generations it), the bridge emits one ``sighting`` event
  carrying the track's whole-body appearance embedding, computed here
  with the edge's AppearanceEmbedder (worker/appearance.py — colour or
  ONNX-ReID over the body crop, never a face). Vehicles are sighted
  the same way, without an embedding: the vehicle path has no
  appearance adapter today, so vehicle merges can only ever happen
  under the coordinator's null-embedding gates, and only once a floor
  position exists (see the floor-point provider below).
- **Violations.** ``ViolationEvents`` consults the bridge once per
  emitted violation, after the gRPC submission, with the violation's
  own event id as the envelope's idempotency base — so the
  coordinator's per-zone episode count is built from exactly the
  violations the backend already received, deduplicated across
  cameras by the merge engine.
- **Carton crossings.** The production counters report each counted
  forward crossing of a line whose spec names a swarm ``point``; the
  bridge turns it into a ``crossing`` event at that point. Two cameras
  watching the same physical point therefore report the same carton
  twice to the coordinator, which counts it once.
- **Counts export.** ``ProductionWindows`` assembles its snapshot
  through the bridge's two-phase protocol: ``cartons_for_window()``
  returns the deduplicated carton figure for the window being closed
  (the per-point identity counts accumulated since the last commit),
  and ``commit_window()`` is called only after the window was handed
  off — the same custody discipline the line counters' reset follows,
  so a poster refusal leaves the swarm figures in the widened window
  instead of losing them.

Failure isolation is the bridge's first contract: every public method
catches everything, logs, and returns. A coordinator that raises, a
store that fills up, an embedder that fails — none of it may reach the
frame loop. When the swarm is disabled or the topology is unconfigured
the factory returns None and the pipeline runs exactly as before.

Floor positions: the envelope wants metres on the floor plane from the
camera's zones_v2 calibration. The supervisor wires the bridge's
``floor_point`` provider to the per-camera floor evaluator's
projection (worker.floor_zones), so a sighting carries a floor
position whenever its camera is calibrated, and None when it is not
(zones v2 off, no synced plan, or no usable calibration for that
camera). Person merges then gain the coordinator's distance gate on
top of appearance evidence; vehicle merges — vehicles carry no
embedding on this path — become possible exactly for calibrated
cameras, under the coordinator's null-embedding fallback gates.
"""

import logging
import threading
import time
from typing import Callable, Dict, List, Optional, Set, Tuple

from worker.counting.line_counter import FORWARD
from worker.swarm.config import coordinator_from_config, parse_swarm_settings
from worker.swarm.coordinator import Coordinator, SwarmCounts
from worker.swarm.events import (
    KIND_CROSSING,
    KIND_SIGHTING,
    KIND_VIOLATION,
    SUBJECT_CARTON,
    SUBJECT_PERSON,
    SUBJECT_VEHICLE,
    SwarmEvent,
)

log = logging.getLogger(__name__)


class SwarmBridge:
    """Feeds one worker's pipelines into one coordinator. Never raises."""

    def __init__(
        self,
        coordinator: Coordinator,
        site_id,
        agent_id: str,
        embedder=None,
        clock: Callable[[], float] = time.time,
        floor_point: Optional[Callable] = None,
        sealed_points: Tuple[str, ...] = (),
        heartbeat_interval_sec: float = 5.0,
    ) -> None:
        self._coordinator = coordinator
        self._site_id = site_id  # str, or a zero-arg callable returning one
        self._agent_id = agent_id
        self._embedder = embedder
        self._clock = clock
        self._floor_point = floor_point
        self._sealed_points = tuple(dict.fromkeys(sealed_points))
        self.heartbeat_interval_sec = float(heartbeat_interval_sec)
        self._lock = threading.Lock()
        # (camera_id, raw track id) -> current local track id, and the
        # generation counter behind it. A tracker recycles ids; the
        # generation keeps a recycled id from being mistaken for the
        # previous subject (its sighting event id must differ, or the
        # coordinator would file the new person under the old identity).
        self._local_ids: Dict[Tuple[str, int], str] = {}
        self._generations: Dict[Tuple[str, int], int] = {}
        # Carton window bookkeeping: per-point identity counts already
        # handed to a closed production window, and the figure computed
        # for the window currently being assembled (committed only on
        # handoff, mirroring the counters' reset-on-custody rule).
        self._reported_cartons: Dict[str, int] = {}
        self._pending_cartons: Optional[int] = None

    @property
    def coordinator(self) -> Optional[Coordinator]:
        """The wrapped coordinator (a read-only handle for relays that
        drive designations, e.g. the persons tracking relay)."""
        return self._coordinator

    # ------------------------------------------------------------------
    # Identity helpers
    # ------------------------------------------------------------------
    def _site(self) -> str:
        try:
            return (self._site_id() if callable(self._site_id) else self._site_id) or ""
        except Exception:
            return ""

    def _local_track_id(self, camera_id: str, track_id: int) -> str:
        """The envelope's local track id for a live track, minting its
        first-sighting generation on first use."""
        key = (camera_id, int(track_id))
        local = self._local_ids.get(key)
        if local is None:
            generation = self._generations.get(key, 0) + 1
            self._generations[key] = generation
            local = "t%dg%d" % (int(track_id), generation)
            self._local_ids[key] = local
        return local

    def _embedding_for(self, frame, detection) -> Optional[Tuple[float, ...]]:
        if self._embedder is None or frame is None:
            return None
        try:
            crop = frame[
                max(int(detection.y1), 0):max(int(detection.y2), 0),
                max(int(detection.x1), 0):max(int(detection.x2), 0),
            ]
            if crop.size == 0:
                return None
            vector = self._embedder.embed(crop)
            if vector is None:
                return None
            return tuple(float(v) for v in vector)
        except Exception as exc:
            log.warning("swarm: appearance embedding failed: %s", exc)
            return None

    def _floor_for(self, camera_id: str, detection) -> Optional[Tuple[float, float]]:
        if self._floor_point is None:
            return None
        try:
            point = self._floor_point(camera_id, detection)
            if point is None:
                return None
            return (float(point[0]), float(point[1]))
        except Exception as exc:
            log.warning("swarm: floor position failed for camera %s: %s", camera_id, exc)
            return None

    def _ingest(self, event: SwarmEvent) -> None:
        try:
            self._coordinator.ingest(event)
        except Exception as exc:
            log.error("swarm: coordinator rejected event %s: %s", event.event_id, exc)

    # ------------------------------------------------------------------
    # Pipeline feed
    # ------------------------------------------------------------------
    def observe_camera(self, camera_id: str, frame, people, vehicles) -> None:
        """Emit first sightings for this camera's new tracks.

        Called from the detection path with the frame's tracked people
        and vehicles. Tracks already sighted are not re-emitted: the
        coordinator attaches later events by (camera, local track), and
        one event file per frame per track would flood the store for no
        decision value. Tracks absent from this call are forgotten, so
        a recycled id starts a new generation next time it appears.
        """
        try:
            site = self._site()
            if not site:
                return
            now = float(self._clock())
            present: Set[Tuple[str, int]] = set()
            for detection in people or ():
                track_id = int(getattr(detection, "track_id", -1))
                if track_id < 0:
                    continue
                key = (camera_id, track_id)
                present.add(key)
                if key in self._local_ids:
                    continue
                local = self._local_track_id(camera_id, track_id)
                self._ingest(SwarmEvent(
                    event_id="sw-%s-%s-sighting" % (camera_id, local),
                    site_id=site,
                    camera_id=camera_id,
                    agent_id=self._agent_id,
                    local_track_id=local,
                    subject_kind=SUBJECT_PERSON,
                    kind=KIND_SIGHTING,
                    observed_at=now,
                    floor_position=self._floor_for(camera_id, detection),
                    embedding=self._embedding_for(frame, detection),
                ))
            for detection in vehicles or ():
                track_id = int(getattr(detection, "track_id", -1))
                if track_id < 0:
                    continue
                key = (camera_id, track_id)
                present.add(key)
                if key in self._local_ids:
                    continue
                local = self._local_track_id(camera_id, track_id)
                self._ingest(SwarmEvent(
                    event_id="sw-%s-%s-sighting" % (camera_id, local),
                    site_id=site,
                    camera_id=camera_id,
                    agent_id=self._agent_id,
                    local_track_id=local,
                    subject_kind=SUBJECT_VEHICLE,
                    kind=KIND_SIGHTING,
                    observed_at=now,
                    floor_position=self._floor_for(camera_id, detection),
                ))
            for key in list(self._local_ids):
                if key[0] == camera_id and key not in present:
                    del self._local_ids[key]
        except Exception as exc:
            log.error("swarm: observe_camera failed for camera %s: %s", camera_id, exc)

    def note_violation(self, camera_id: str, event_id: str, track_id: int, zone_id: str) -> None:
        """Record one emitted violation against its local track.

        The envelope id derives from the violation's own gRPC event id,
        so a re-emission of the same violation is the same swarm event.
        A violation for a track with no sighting on file (the frame's
        detection pass and the violation can straddle a track recycle)
        still lands: it files under the track's current generation id,
        which the coordinator treats as that track's identity.
        """
        try:
            site = self._site()
            if not site or not event_id or not zone_id:
                return
            local = self._local_ids.get((camera_id, int(track_id))) or "t%d" % int(track_id)
            self._ingest(SwarmEvent(
                event_id="%s.%s" % (event_id, local),
                site_id=site,
                camera_id=camera_id,
                agent_id=self._agent_id,
                local_track_id=local,
                subject_kind=SUBJECT_PERSON,
                kind=KIND_VIOLATION,
                observed_at=float(self._clock()),
                zone_id=zone_id,
            ))
        except Exception as exc:
            log.error("swarm: note_violation failed for camera %s: %s", camera_id, exc)

    def note_crossing(self, camera_id: str, spec, event) -> None:
        """Record one counted production crossing as a swarm crossing.

        Only forward crossings of the carton-sealing role at a point
        the deployment named (``point`` in PRODUCTION_LINES_JSON) carry
        swarm identity: other roles are not carton crossings in the
        envelope's terms, and an unnamed point cannot be matched
        against the topology's conveyor links. The envelope id names
        the camera, point, item track and the bridge-clock instant of
        the crossing — unique per physical crossing in this process.
        (Crossings are generated exactly once, by the counter that
        counted them; unlike sightings they are not re-emitted after a
        restart, so their ids need uniqueness, not cross-process
        stability.)
        """
        try:
            if spec is None or event is None:
                return
            if getattr(spec, "role", None) != "cartons_sealed":
                return
            point_id = getattr(spec, "point_id", None)
            if not point_id:
                return
            if getattr(event, "direction", None) != FORWARD:
                return
            site = self._site()
            if not site:
                return
            track_key = "item-%s" % (event.track_id,)
            now = float(self._clock())
            self._ingest(SwarmEvent(
                event_id="sw-%s-%s-%s-%.3f" % (camera_id, point_id, track_key, now),
                site_id=site,
                camera_id=camera_id,
                agent_id=self._agent_id,
                local_track_id=track_key,
                subject_kind=SUBJECT_CARTON,
                kind=KIND_CROSSING,
                observed_at=now,
                point_id=point_id,
            ))
        except Exception as exc:
            log.error("swarm: note_crossing failed for camera %s: %s", camera_id, exc)

    # ------------------------------------------------------------------
    # Production-window export (the ProductionWindows seam protocol)
    # ------------------------------------------------------------------
    def cartons_for_window(self) -> Optional[int]:
        """Deduplicated cartons sealed since the last committed window.

        Sums the coordinator's per-point identity counts over the
        sealing points and subtracts what earlier windows already
        reported. Returns None on any failure — the windows assembler
        then keeps the line counters' own figure rather than a guess.
        """
        try:
            counts = self._coordinator.counts()
            total = 0
            for point in self._sealed_points:
                current = counts.cartons_by_point.get(point, 0)
                total += max(0, current - self._reported_cartons.get(point, 0))
            with self._lock:
                self._pending_cartons = total
            return total
        except Exception as exc:
            log.error("swarm: cartons_for_window failed: %s", exc)
            return None

    def commit_window(self) -> None:
        """Mark the assembled window's cartons as reported.

        Called by ProductionWindows only after the window was handed
        off (or closed locally with no ingestion configured) — the
        same moment the line counters reset. Also logs the canonical
        counts, including the per-zone violation episodes, which have
        no production-snapshot field: the log line is their delivery
        until a backend surface exists for them.
        """
        try:
            counts = self._coordinator.counts()
            with self._lock:
                for point in self._sealed_points:
                    self._reported_cartons[point] = counts.cartons_by_point.get(point, 0)
                self._pending_cartons = None
            log.info("swarm counts at window close: %s", counts.to_dict())
        except Exception as exc:
            log.error("swarm: commit_window failed: %s", exc)

    # ------------------------------------------------------------------
    # Supervisor feed: heartbeat + failover
    # ------------------------------------------------------------------
    def tick(self, now_epoch: float, camera_ids) -> None:
        """One heartbeat tick: record liveness, apply any reassignment.

        Deterministic coordinator logic; the bridge only supplies the
        clock reading and this worker's camera list. Reassignment moves
        are logged — in this single-process adoption the cameras all
        belong to this worker, so a plan that moves a camera onto
        another agent is a deployment signal (that agent's worker must
        start the pipeline), not something this process can act on.
        """
        try:
            self._coordinator.record_heartbeat(
                self._agent_id, float(now_epoch), tuple(camera_ids or ())
            )
            plan = self._coordinator.reassignment_plan(float(now_epoch))
            if plan.moves:
                log.warning("swarm reassignment plan: %s", plan.moves)
                self._coordinator.apply_reassignment(plan)
            if plan.unassigned:
                log.warning("swarm cameras with no live agent: %s", plan.unassigned)
        except Exception as exc:
            log.error("swarm: tick failed: %s", exc)

    def counts(self) -> Optional[SwarmCounts]:
        try:
            return self._coordinator.counts()
        except Exception as exc:
            log.error("swarm: counts failed: %s", exc)
            return None


def sealed_points_from_lines(lines_by_camera) -> Tuple[str, ...]:
    """The swarm points that seal cartons, from the production config.

    A point seals cartons when a ``cartons_sealed`` line names it via
    the spec's ``point`` key — the same string the topology's conveyor
    links use. Order is configuration order, deduplicated.
    """
    points: List[str] = []
    for specs in (lines_by_camera or {}).values():
        for spec in specs or ():
            point = getattr(spec, "point_id", None)
            if getattr(spec, "role", None) == "cartons_sealed" and point and point not in points:
                points.append(point)
    return tuple(points)


def bridge_from_config(config, embedder=None, lines_by_camera=None, floor_point=None) -> Optional[SwarmBridge]:
    """Build the live bridge from a WorkerConfig, or None when inert.

    Inert means the swarm flag is off, the topology is empty, or the
    store cannot be opened (``coordinator_from_config`` owns those
    refusals and logs them). A failure here must never stop the worker
    starting, so construction errors are caught and also yield None.

    ``floor_point`` is the supervisor's provider —
    ``(camera_id, detection) -> (x, y) | None`` — wired to the zones_v2
    floor evaluators; without it sightings carry no floor position.
    """
    try:
        coordinator = coordinator_from_config(config)
        if coordinator is None:
            return None
        settings = parse_swarm_settings(getattr(config, "swarm_config_json", ""))
        return SwarmBridge(
            coordinator,
            site_id=lambda: config.site_id,
            agent_id=getattr(config, "worker_id", "") or "worker",
            embedder=embedder,
            floor_point=floor_point,
            sealed_points=sealed_points_from_lines(lines_by_camera),
            heartbeat_interval_sec=settings.heartbeat_interval_sec,
        )
    except Exception as exc:
        log.error("swarm: bridge construction failed; swarm adoption disabled: %s", exc)
        return None
