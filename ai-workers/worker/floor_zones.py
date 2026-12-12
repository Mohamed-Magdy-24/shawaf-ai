"""Floor-plane zone evaluation for one camera (Zone Engine v2 live path).

The legacy path evaluates a normalised 2D polygon drawn on the camera
image (`worker.rules.IntrusionRuleEvaluator` over `ZonePresence`'s
polygon). This collaborator is its calibrated replacement, behind
``ZONES_V2_ENABLED``: it reads the site's current
:class:`~worker.zones_sync.plan.FloorPlan` from the shared store,
projects each tracked person's foot point through this camera's
homography onto the factory floor, and runs the shared floor map —
the `worker.zones_v2` zone engine (hysteresis + dwell membership) and
one dual-tripwire door machine per door — over those floor points.

Semantics, deliberately narrow:

- **Intruders** are the detections whose confirmed entry into a
  `restricted_entry` floor zone happened on this frame — one emission
  per person per zone episode, the floor-plane counterpart of the
  legacy evaluator's cooldown-gated alerts (a person standing in the
  zone does not re-alert every sampled frame). The pipeline emits
  them through the existing violation path
  (`ViolationEvents.emit_intrusion`), so a floor intrusion is
  indistinguishable downstream from a legacy one. `occupied` on the
  result still reports anyone confirmed inside, for clip following.
- **Door events** (approach / entry / exit / loitering) are returned
  and also handed to the optional ``door_event_sink`` — the
  supervisor wires it to the persons dwell tracker, which is the
  caller `worker.persons.dwell` was built for. An approach is only
  ever an approach: it reaches the sink as data, and nothing in this
  module or the dwell tracker turns it into a violation.
- **Zone events** (entered/exited any zone type) are returned for the
  pipeline to log; other zone types keep their meaning with their own
  consumers (the smoking and PPE paths are separate detectors).
- **Entry/exit candidates** (``entries`` / ``exits``) pair each
  confirmed entered/exited event with its detection and zone identity
  for *every* zone type — the candidate source role rules evaluate
  (ROLE_BASED_RULES s.3.2: a worker in a zone that is not his place
  violates even when the zone is not ``restricted_entry``). They are
  data only; with role rules off nothing consumes them and the frame
  path is unchanged.

Activation is per camera and honest: the evaluator is *active* only
when a plan is held, the plan carries at least one zone or door, and
this camera has a usable homography. An uncalibrated camera — or a
site with an empty floor plan — reports inactive and the pipeline
keeps using the legacy path for that camera. When the flag is off the
supervisor never builds an evaluator at all, and the pipeline's frame
path is exactly the pre-adoption one.

State: the zone engine and door machines are rebuilt whenever the
plan version changes (an operator edit restarts membership cleanly,
the same rule the zone engine applies to out-of-schedule zones), and
track state is otherwise left to the machines themselves — a track
that vanishes simply stops being fed, like the legacy zone timer.
"""

import logging
from dataclasses import dataclass, field
from datetime import datetime
from typing import Callable, Dict, List, Optional, Sequence, Tuple

import numpy as np

from worker.zones_sync.client import FloorPlanStore
from worker.zones_sync.plan import FloorPlan
from worker.zones_v2.doors import Door, DoorEvent
from worker.zones_v2.geometry import bbox_floor_point
from worker.zones_v2.zones import ZoneEngine, ZoneEvent

log = logging.getLogger(__name__)

#: The door-event sink: (event, wall time of the frame that produced it).
#: The persons dwell tracker's `observe` has exactly this shape.
DoorEventSink = Callable[[DoorEvent, datetime], None]


@dataclass(frozen=True)
class ZoneCandidate:
    """One confirmed zone entry/exit, with its person and zone identity."""

    person: object
    zone_id: str
    zone_name: str
    zone_type: str


@dataclass
class FloorEvaluation:
    """One sampled frame's floor-plane outcome for one camera.

    `intruders` holds only the people whose restricted-zone entry was
    confirmed on this frame (episode-based emission; see the module
    docstring), while `occupied` reports anyone confirmed inside a
    restricted_entry zone right now.
    """

    active: bool
    intruders: List = field(default_factory=list)
    zone_events: List[ZoneEvent] = field(default_factory=list)
    door_events: List[DoorEvent] = field(default_factory=list)
    occupied: bool = False
    entries: List[ZoneCandidate] = field(default_factory=list)
    exits: List[ZoneCandidate] = field(default_factory=list)


class FloorZoneEvaluator:
    """Per-camera floor evaluation over the shared synced floor plan."""

    def __init__(
        self,
        camera_id: str,
        store: FloorPlanStore,
        door_event_sink: Optional[DoorEventSink] = None,
    ) -> None:
        self.camera_id = camera_id
        self._store = store
        self._sink = door_event_sink
        self._version = ""
        self._plan: Optional[FloorPlan] = None
        self._homography: Optional[np.ndarray] = None
        self._engine: Optional[ZoneEngine] = None
        self._doors: Dict[str, Door] = {}
        self._restricted_ids: Sequence[str] = ()

    # -- plan state ------------------------------------------------------------

    @property
    def active(self) -> bool:
        """True when floor evaluation can run for this camera right now."""
        self.refresh()
        return self._engine is not None

    def refresh(self) -> bool:
        """Rebuild the engine/machines if the store's plan changed.

        Cheap on the steady path (one version comparison). Returns
        True when a rebuild happened.
        """
        plan = self._store.current()
        version = plan.version if plan is not None else ""
        if version == self._version:
            return False
        self._version = version
        self._plan = plan
        self._homography = None
        self._engine = None
        self._doors = {}
        self._restricted_ids = ()
        if plan is None:
            return True
        homography = plan.homography_for(self.camera_id)
        if homography is None:
            log.info(
                "zones v2: camera %s has no usable calibration; legacy zone path stays in charge",
                self.camera_id,
            )
            return True
        # The homography is recorded before the empty-plan check: the
        # zone engine needs zones or doors to run, but the projection
        # (floor_point_for) only needs the calibration.
        self._homography = homography
        if not plan.zones and not plan.doors:
            log.info("zones v2: floor plan is empty; legacy zone path stays in charge")
            return True
        self._engine = plan.zone_engine()
        self._doors = plan.door_machines()
        self._restricted_ids = plan.restricted_zone_ids()
        log.info(
            "zones v2 active for camera %s: %d zones (%d restricted), %d doors (plan %s)",
            self.camera_id, len(plan.zones), len(self._restricted_ids),
            len(plan.doors), version[:12],
        )
        return True

    # -- evaluation --------------------------------------------------------------

    def evaluate(
        self,
        people: Sequence,
        now_mono: float,
        wall_at: datetime,
        when: Optional[datetime] = None,
    ) -> FloorEvaluation:
        """Evaluate one sampled frame's tracked people on the floor plane.

        `people` are detections with `track_id` set (the pipeline's
        people tracker output). Never raises: a projection failure for
        one person skips that person, and a sink failure is logged —
        the frame loop must not die for a floor-plan problem.
        """
        self.refresh()
        if self._engine is None or self._homography is None:
            return FloorEvaluation(active=False)
        zone_events: List[ZoneEvent] = []
        door_events: List[DoorEvent] = []
        for person in people:
            track_id = int(getattr(person, "track_id", -1))
            if track_id < 0:
                continue
            try:
                floor_point = bbox_floor_point(
                    self._homography,
                    (person.x1, person.y1, person.x2, person.y2),
                )
            except ValueError:
                continue  # foot point on the horizon line: no floor position
            zone_events.extend(self._engine.update(track_id, floor_point, now_mono, when))
            for door in self._doors.values():
                door_events.extend(door.update(track_id, floor_point, now_mono))
        if self._sink is not None:
            for event in door_events:
                try:
                    self._sink(event, wall_at)
                except Exception as exc:
                    log.error("door event sink failed on %s: %s", event.door_id, exc)
        zones_by_id = {zone.zone_id: zone for zone in self._plan.zones}
        people_by_track = {
            int(getattr(person, "track_id", -1)): person for person in people
        }

        def _candidates(kind: str) -> List[ZoneCandidate]:
            out = []
            for event in zone_events:
                if event.kind != kind:
                    continue
                person = people_by_track.get(event.track_id)
                zone = zones_by_id.get(event.zone_id)
                if person is None or zone is None:
                    continue
                out.append(ZoneCandidate(
                    person=person,
                    zone_id=zone.zone_id,
                    zone_name=zone.name or zone.zone_id,
                    zone_type=zone.zone_type.value,
                ))
            return out

        entered_restricted = {
            event.track_id for event in zone_events
            if event.kind == "entered" and event.zone_id in self._restricted_ids
        }
        intruders = [
            person for person in people
            if int(getattr(person, "track_id", -1)) in entered_restricted
        ]
        occupied = any(
            int(getattr(person, "track_id", -1)) >= 0
            and any(self._engine.is_inside(int(person.track_id), zone_id)
                    for zone_id in self._restricted_ids)
            for person in people
        )
        return FloorEvaluation(
            active=True, intruders=intruders,
            zone_events=zone_events, door_events=door_events,
            occupied=occupied,
            entries=_candidates("entered"), exits=_candidates("exited"),
        )

    def floor_point_for(self, detection) -> Optional[Tuple[float, float]]:
        """The floor position of one detection, or None.

        The projection half of `evaluate` without the zone/door
        machines: consumers that need positions but not membership —
        the swarm bridge's floor-point provider — read them here, so
        the foot-point rule lives in exactly one place. Available
        whenever this camera has a usable calibration, even when the
        plan carries no zones or doors for the engine to run; None
        when the camera is uncalibrated or the detection's foot point
        sits on the horizon line.
        """
        self.refresh()
        if self._homography is None:
            return None
        try:
            point = bbox_floor_point(
                self._homography,
                (detection.x1, detection.y1, detection.x2, detection.y2),
            )
        except ValueError:
            return None
        return (float(point[0]), float(point[1]))

    def is_inside(self, track_id: int, zone_id: str) -> bool:
        """Confirmed membership lookup (observability and tests)."""
        self.refresh()
        if self._engine is None:
            return False
        return self._engine.is_inside(track_id, zone_id)

    def zones_for(self, track_id: int) -> List[ZoneCandidate]:
        """Zones this track is confirmed inside right now.

        The PPE candidate source's zone lookup (ROLE_BASED_RULES
        s.3.2): a mask/hairnet observation is judged against the
        place the person is standing in. ``person`` is None here —
        the caller holds the detection. Empty when inactive.
        """
        self.refresh()
        if self._engine is None or self._plan is None:
            return []
        return [
            ZoneCandidate(
                person=None,
                zone_id=zone.zone_id,
                zone_name=zone.name or zone.zone_id,
                zone_type=zone.zone_type.value,
            )
            for zone in self._plan.zones
            if self._engine.is_inside(int(track_id), zone.zone_id)
        ]
