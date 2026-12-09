"""The swarm coordinator: identity merging, counting, failover.

Design doc s.5.3/s.5.4. Edge agents are stateless about identity; this is
the only component that decides two local tracks are one physical
subject, and it publishes the counts that follow from those decisions:

- the same carton seen by two cameras counts ONCE;
- the same person seen by two cameras is ONE violation.

How a merge works here:

- Every local track first becomes a provisional global identity. A merge
  never moves membership between identities — it records a link
  (``absorbed_into``) plus a MergeRecord carrying the full evidence
  (camera pair, time delta, floor distance, embedding similarity, rule).
  Counting resolves through the links.
- Because membership never moves, an unmerge is exact: clear the link,
  mark the record reverted, and both identities — and their counts — are
  what they were before the merge. Chains behave the same way.
- The engine is deterministic: decisions are functions of the ingested
  events and the config, never of a wall clock, so replaying a store
  reproduces the same membership (see ``Coordinator.restore``).

Merge rules (all thresholds from SwarmConfig):

- Persons/vehicles: a candidate identity must share a camera relation
  (same camera, or a topology overlap pair), be inside the time window,
  be inside the floor-distance gate when both positions are known, and —
  when both sides carry appearance embeddings — clear the similarity
  threshold. Embeddings veto: two people standing in the same place at
  the same time with dissimilar embeddings do NOT merge.
- Null embeddings: when either side has no embedding, topology + time +
  floor proximity must carry the decision alone under the tightened
  ``null_embedding_*`` gates, and the record says so.
- Ambiguity: when two candidates clear the gates with near-equal scores,
  nothing merges. A missed merge double-counts visibly and can be merged
  by hand; a wrong merge hides a second person.
- Cartons: identity is carried by the conveyor, not appearance — a
  crossing joins the identity that crossed the same point moments ago
  from an overlapping camera (same physical crossing, two reports), or
  the identity that crossed the linked upstream point inside the line's
  transit window. An SKU mismatch on a transit candidate is an integrity
  alert, never a merge (design s.4's rule, applied at identity level).

Failover: heartbeats land in the store; liveness is a deterministic
function of the recorded heartbeats and a caller-supplied ``now``. A dead
agent's cameras are planned onto the least-loaded live agent. A dead
agent's in-flight events are safe by construction: event ids are the
idempotency key, so the replacement agent re-emitting them changes
nothing (ingest reports them as duplicates).

Designated-person tracking (designation.py) rides on top of ingest: an
operator may designate one identity — by registry person_id or by
global id — and every later sighting of it (followed through merges)
emits a PositionUpdate for the UI's live trail. Designation never
changes a merge decision; it only observes them.
"""

import logging
import threading
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Set, Tuple

from worker.swarm.config import SwarmConfig
from worker.swarm.designation import PositionUpdate, TrackDesignation
from worker.swarm.events import (
    KIND_CROSSING,
    SUBJECT_CARTON,
    SUBJECT_PERSON,
    SwarmEvent,
    embedding_similarity,
    event_from_dict,
    floor_distance,
)
from worker.swarm.store import EventStore
from worker.swarm.topology import CameraTopology

log = logging.getLogger(__name__)

RULE_PERSON_OVERLAP = "person_overlap"
RULE_VEHICLE_CONTINUITY = "vehicle_continuity"
RULE_NULL_EMBEDDING_FALLBACK = "null_embedding_fallback"
RULE_CARTON_SAME_POINT = "carton_same_point"
RULE_CARTON_TRANSIT = "carton_transit"


@dataclass
class GlobalIdentity:
    """One physical subject as the coordinator currently believes.

    Membership (tracks, event ids) never leaves this object; merging
    links identities instead of moving members, which is what makes
    unmerge exact.
    """

    global_id: str
    subject_kind: str
    tracks: Set[Tuple[str, str]] = field(default_factory=set)
    event_ids: List[str] = field(default_factory=list)
    absorbed_into: Optional[str] = None


@dataclass
class MergeRecord:
    """One merge decision, with the evidence that produced it."""

    merge_id: str
    survivor_id: str
    absorbed_id: str
    decided_at: float
    rule: str
    evidence: Dict[str, object]
    active: bool = True

    def to_dict(self) -> Dict[str, object]:
        return {
            "merge_id": self.merge_id,
            "survivor_id": self.survivor_id,
            "absorbed_id": self.absorbed_id,
            "decided_at": self.decided_at,
            "rule": self.rule,
            "evidence": self.evidence,
            "active": self.active,
        }


@dataclass(frozen=True)
class IngestResult:
    """What one ingest did. ``duplicate`` means the event changed nothing."""

    event_id: str
    duplicate: bool
    global_id: Optional[str] = None
    merge_id: Optional[str] = None
    alert: Optional[str] = None


@dataclass
class SwarmCounts:
    """Counts over merged identities — the numbers the dashboard publishes."""

    persons: int = 0
    vehicles: int = 0
    cartons: int = 0
    violations_by_zone: Dict[str, int] = field(default_factory=dict)
    cartons_by_point: Dict[str, int] = field(default_factory=dict)
    active_merges: int = 0
    absorbed_identities: int = 0

    def to_dict(self) -> Dict[str, object]:
        return {
            "persons": self.persons,
            "vehicles": self.vehicles,
            "cartons": self.cartons,
            "violations_by_zone": dict(self.violations_by_zone),
            "cartons_by_point": dict(self.cartons_by_point),
            "active_merges": self.active_merges,
            "absorbed_identities": self.absorbed_identities,
        }


@dataclass(frozen=True)
class AgentStatus:
    agent_id: str
    last_heartbeat: float
    alive: bool
    camera_ids: Tuple[str, ...]


@dataclass(frozen=True)
class ReassignmentPlan:
    """Deterministic failover plan: camera -> new agent, plus the rest."""

    moves: Dict[str, str]
    unassigned: List[str]


class Coordinator:
    """Merges identities across cameras and publishes deduped counts."""

    def __init__(
        self,
        settings: SwarmConfig,
        topology: CameraTopology,
        store: EventStore,
    ) -> None:
        self._settings = settings
        self._topology = topology
        self._store = store
        self._lock = threading.RLock()
        self._identities: Dict[str, GlobalIdentity] = {}
        self._track_index: Dict[Tuple[str, str], str] = {}
        self._events: Dict[str, SwarmEvent] = {}
        self._merges: Dict[str, MergeRecord] = {}
        self._identity_seq = 0
        self._merge_seq = 0
        # Designated-person tracking (designation.py): operator state,
        # deliberately not part of the event store — a designation is
        # time-boxed and re-issued by the UI after a restart.
        self._designation: Optional[TrackDesignation] = None
        self._designated_root: Optional[str] = None  # root identity a person_id target resolved to
        self._position_updates: List[PositionUpdate] = []
        self.on_position_update: List = []  # callbacks(PositionUpdate), e.g. a UI bridge

    # ------------------------------------------------------------------
    # Construction / restore
    # ------------------------------------------------------------------
    @classmethod
    def restore(
        cls, settings: SwarmConfig, topology: CameraTopology, store: EventStore
    ) -> "Coordinator":
        """Rebuild a coordinator by replaying its store.

        Events replay in (observed_at, event_id) order through the same
        deterministic engine, then recorded unmerges are re-applied —
        matched by the absorbed identity's event-id fingerprint, since
        event ids are the durable keys (global/merge ids are
        coordinator-local labels and may be re-issued in replay order).
        Nothing is written back to the store during a restore.
        """
        coordinator = cls(settings=settings, topology=topology, store=store)
        events = sorted(store.events(), key=lambda e: (e.observed_at, e.event_id))
        for event in events:
            coordinator._ingest(event, write=False)
        for record in store.records("unmerges"):
            coordinator._reapply_unmerge(record)
        return coordinator

    def _reapply_unmerge(self, record: Dict[str, object]) -> None:
        fingerprint = set(record.get("absorbed_event_ids") or [])
        if not fingerprint:
            return
        for merge in self._merges.values():
            absorbed = self._identities.get(merge.absorbed_id)
            if (
                merge.active
                and absorbed is not None
                and set(absorbed.event_ids) == fingerprint
            ):
                absorbed.absorbed_into = None
                merge.active = False
                return

    # ------------------------------------------------------------------
    # Ingest
    # ------------------------------------------------------------------
    def ingest_dict(self, data: object) -> Optional[IngestResult]:
        """Validate and ingest one envelope dict (None when invalid)."""
        event = event_from_dict(data)
        if event is None:
            return None
        return self.ingest(event)

    def ingest(self, event: SwarmEvent) -> IngestResult:
        with self._lock:
            result = self._ingest(event, write=True)
            if not result.duplicate and result.global_id is not None:
                self._note_designated(event, result.global_id)
            return result

    # ------------------------------------------------------------------
    # Designated-person tracking (see designation.py)
    # ------------------------------------------------------------------
    def designate(self, designation: TrackDesignation) -> None:
        """Follow one identity (registry person or appearance cluster).

        Replaces any current designation — an operator tracks one
        person at a time, and a stale trail for the previous target
        would be worse than none.
        """
        with self._lock:
            self._designation = designation
            self._designated_root = None

    def clear_designation(self) -> None:
        with self._lock:
            self._designation = None
            self._designated_root = None

    @property
    def designation(self) -> Optional[TrackDesignation]:
        return self._designation

    def take_position_updates(self) -> List[PositionUpdate]:
        """Drain the position updates emitted since the last call."""
        with self._lock:
            updates, self._position_updates = self._position_updates, []
            return updates

    def _note_designated(self, event: SwarmEvent, global_id: str) -> None:
        """Emit a PositionUpdate when this sighting is the designated person.

        Called only from live ingest (never during a restore replay).
        Identities are compared through link resolution, so a merge
        that absorbs the designated identity moves the trail to the
        survivor instead of ending it.
        """
        designation = self._designation
        if designation is None or event.subject_kind != SUBJECT_PERSON:
            return
        if not designation.live_at(event.observed_at):
            return
        root = self._resolve(global_id)
        matched = False
        if designation.global_id is not None:
            matched = root == self._resolve(designation.global_id)
        else:
            if event.person_id is not None and event.person_id == designation.person_id:
                self._designated_root = root
                matched = True
            elif self._designated_root is not None:
                matched = root == self._resolve(self._designated_root)
        if not matched:
            return
        update = PositionUpdate(
            designation_id=designation.designation_id,
            global_id=root,
            camera_id=event.camera_id,
            observed_at=event.observed_at,
            floor_position=event.floor_position,
            ptz_capable=self._topology.ptz_capable(event.camera_id),
            person_id=designation.person_id or event.person_id,
        )
        self._position_updates.append(update)
        del self._position_updates[:-500]  # a trail is a live view, not an archive
        for callback in self.on_position_update:
            try:
                callback(update)
            except Exception:
                pass

    def _ingest(self, event: SwarmEvent, write: bool) -> IngestResult:
        if event.event_id in self._events or (write and self._store.has_event(event.event_id)):
            return IngestResult(event_id=event.event_id, duplicate=True)
        if write:
            self._store.append_event(event)
        self._events[event.event_id] = event

        track_key = (event.camera_id, event.local_track_id)
        known = self._track_index.get(track_key)
        if known is not None:
            identity = self._identities[known]
            identity.event_ids.append(event.event_id)
            return IngestResult(
                event_id=event.event_id,
                duplicate=False,
                global_id=self._resolve(identity.global_id),
            )

        provisional = self._new_identity(event)
        if event.subject_kind == SUBJECT_CARTON:
            return self._ingest_carton(event, provisional, write)
        return self._ingest_person_like(event, provisional, write)

    def _new_identity(self, event: SwarmEvent) -> GlobalIdentity:
        self._identity_seq += 1
        identity = GlobalIdentity(
            global_id="g-%06d" % self._identity_seq,
            subject_kind=event.subject_kind,
        )
        identity.tracks.add((event.camera_id, event.local_track_id))
        identity.event_ids.append(event.event_id)
        self._identities[identity.global_id] = identity
        self._track_index[(event.camera_id, event.local_track_id)] = identity.global_id
        return identity

    # ------------------------------------------------------------------
    # Person / vehicle merging
    # ------------------------------------------------------------------
    def _ingest_person_like(
        self, event: SwarmEvent, provisional: GlobalIdentity, write: bool
    ) -> IngestResult:
        scored: List[Tuple[float, GlobalIdentity, Dict[str, object], str]] = []
        for candidate in self._neighbourhood_identities(event.camera_id, event.subject_kind):
            if candidate.global_id == provisional.global_id:
                continue
            verdict = self._person_candidate(event, candidate)
            if verdict is not None:
                score, evidence, rule = verdict
                scored.append((score, candidate, evidence, rule))
        if not scored:
            return IngestResult(
                event_id=event.event_id, duplicate=False, global_id=provisional.global_id
            )
        scored.sort(key=lambda item: (-item[0], item[1].global_id))
        best_score, best, evidence, rule = scored[0]
        if len(scored) > 1 and best_score - scored[1][0] < self._settings.ambiguity_margin:
            log.info(
                "swarm: ambiguous match for event %s (%.3f vs %.3f); not merging",
                event.event_id, best_score, scored[1][0],
            )
            return IngestResult(
                event_id=event.event_id, duplicate=False, global_id=provisional.global_id
            )
        record = self._merge(
            survivor=best, absorbed=provisional, at=event.observed_at,
            rule=rule, evidence=evidence, write=write,
        )
        return IngestResult(
            event_id=event.event_id, duplicate=False,
            global_id=best.global_id, merge_id=record.merge_id,
        )

    def _person_candidate(
        self, event: SwarmEvent, candidate: GlobalIdentity
    ) -> Optional[Tuple[float, Dict[str, object], str]]:
        """Score one candidate identity against a fresh sighting.

        Returns (score, evidence, rule) when every applicable gate
        passes, else None. Gates per the module docstring.
        """
        cluster_events = self._cluster_events(candidate)
        if not cluster_events:
            return None
        latest = max(cluster_events, key=lambda e: (e.observed_at, e.event_id))

        cameras = {e.camera_id for e in cluster_events}
        related = event.camera_id in cameras or any(
            self._topology.overlaps(event.camera_id, cam) for cam in cameras
        )
        if not related:
            return None

        subject = event.subject_kind
        cand_embedding = self._latest_embedding(cluster_events)
        sim = embedding_similarity(event.embedding, cand_embedding)
        dist = floor_distance(event.floor_position, latest.floor_position)
        delta_t = abs(event.observed_at - latest.observed_at)

        if sim is not None:
            # Appearance evidence exists on both sides: it must agree,
            # and the design's window/distance gates apply.
            if sim < self._settings.embedding_threshold_for(subject):
                return None
            if delta_t > self._settings.window_for(subject):
                return None
            if dist is not None and dist > self._settings.max_distance_for(subject):
                return None
            score = sim
            rule = (
                RULE_VEHICLE_CONTINUITY if subject == "vehicle" else RULE_PERSON_OVERLAP
            )
        else:
            # Null-embedding fallback: topology + time + floor proximity
            # alone, under the tightened gates. Without a floor position
            # on both sides there is not enough evidence to merge.
            if dist is None:
                return None
            if delta_t > self._settings.null_embedding_window_sec:
                return None
            if dist > self._settings.null_embedding_max_distance_m:
                return None
            score = 1.0 - dist / self._settings.null_embedding_max_distance_m
            rule = RULE_NULL_EMBEDDING_FALLBACK

        evidence = {
            "camera_pair": [latest.camera_id, event.camera_id],
            "delta_t_sec": delta_t,
            "floor_distance_m": dist,
            "embedding_similarity": sim,
            "matched_event_id": latest.event_id,
        }
        return score, evidence, rule

    # ------------------------------------------------------------------
    # Carton merging (conveyor-carried identity)
    # ------------------------------------------------------------------
    def _ingest_carton(
        self, event: SwarmEvent, provisional: GlobalIdentity, write: bool
    ) -> IngestResult:
        # 1) Same physical crossing, reported by a second camera.
        same_point = self._same_point_candidate(event)
        if same_point is not None:
            candidate, evidence = same_point
            record = self._merge(
                survivor=candidate, absorbed=provisional, at=event.observed_at,
                rule=RULE_CARTON_SAME_POINT, evidence=evidence, write=write,
            )
            return IngestResult(
                event_id=event.event_id, duplicate=False,
                global_id=candidate.global_id, merge_id=record.merge_id,
            )
        # 2) Conveyor transit from a linked upstream point.
        transit, alert = self._transit_candidate(event, write)
        if transit is not None:
            candidate, evidence = transit
            record = self._merge(
                survivor=candidate, absorbed=provisional, at=event.observed_at,
                rule=RULE_CARTON_TRANSIT, evidence=evidence, write=write,
            )
            return IngestResult(
                event_id=event.event_id, duplicate=False,
                global_id=candidate.global_id, merge_id=record.merge_id,
            )
        return IngestResult(
            event_id=event.event_id, duplicate=False,
            global_id=provisional.global_id, alert=alert,
        )

    def _crossings(self, identity: GlobalIdentity) -> List[SwarmEvent]:
        return [
            self._events[eid]
            for eid in self._cluster_event_ids(identity)
            if self._events[eid].kind == KIND_CROSSING
        ]

    def _same_point_candidate(
        self, event: SwarmEvent
    ) -> Optional[Tuple[GlobalIdentity, Dict[str, object]]]:
        best: Optional[Tuple[float, GlobalIdentity, SwarmEvent]] = None
        for candidate in self._root_identities():
            if candidate.subject_kind != SUBJECT_CARTON:
                continue
            for crossing in self._crossings(candidate):
                if crossing.point_id != event.point_id or crossing.event_id == event.event_id:
                    continue
                if not (
                    crossing.camera_id == event.camera_id
                    or self._topology.overlaps(crossing.camera_id, event.camera_id)
                ):
                    continue
                if (
                    crossing.sku is not None
                    and event.sku is not None
                    and crossing.sku != event.sku
                ):
                    continue
                delta_t = abs(event.observed_at - crossing.observed_at)
                if delta_t > self._settings.carton_same_point_window_sec:
                    continue
                if best is None or delta_t < best[0]:
                    best = (delta_t, candidate, crossing)
        if best is None:
            return None
        delta_t, candidate, crossing = best
        evidence = {
            "camera_pair": [crossing.camera_id, event.camera_id],
            "delta_t_sec": delta_t,
            "point_id": event.point_id,
            "sku": event.sku,
            "matched_event_id": crossing.event_id,
        }
        return candidate, evidence

    def _transit_candidate(
        self, event: SwarmEvent, write: bool
    ) -> Tuple[Optional[Tuple[GlobalIdentity, Dict[str, object]]], Optional[str]]:
        if not event.point_id:
            return None, None
        alert: Optional[str] = None
        for link in self._topology.links_into(event.point_id):
            for candidate in self._root_identities():
                if candidate.subject_kind != SUBJECT_CARTON:
                    continue
                upstream = [
                    c for c in self._crossings(candidate) if c.point_id == link.from_point
                ]
                if not upstream:
                    continue
                last = max(upstream, key=lambda e: (e.observed_at, e.event_id))
                delta_t = event.observed_at - last.observed_at
                if not link.carries(delta_t):
                    continue
                if (
                    last.sku is not None
                    and event.sku is not None
                    and last.sku != event.sku
                ):
                    # Right carton slot, wrong print: an integrity alert,
                    # never a merge (design s.4).
                    alert = (
                        "sku_mismatch: carton at %s (sku %r) cannot be the carton "
                        "that crossed %s (sku %r) on %s"
                        % (event.point_id, event.sku, link.from_point, last.sku, link.line_id)
                    )
                    if write:
                        self._store.append_record("alerts", {
                            "alert_id": "a-%s" % event.event_id,
                            "kind": "sku_mismatch",
                            "event_id": event.event_id,
                            "line_id": link.line_id,
                            "from_point": link.from_point,
                            "to_point": event.point_id,
                            "expected_sku": last.sku,
                            "observed_sku": event.sku,
                            "at": event.observed_at,
                        })
                    continue
                evidence = {
                    "line_id": link.line_id,
                    "from_point": link.from_point,
                    "to_point": event.point_id,
                    "delta_t_sec": delta_t,
                    "transit_window_sec": [link.transit_min_sec, link.transit_max_sec],
                    "sku": event.sku,
                    "matched_event_id": last.event_id,
                }
                return (candidate, evidence), alert
        return None, alert

    # ------------------------------------------------------------------
    # Merge / unmerge
    # ------------------------------------------------------------------
    def _merge(
        self,
        survivor: GlobalIdentity,
        absorbed: GlobalIdentity,
        at: float,
        rule: str,
        evidence: Dict[str, object],
        write: bool,
    ) -> MergeRecord:
        self._merge_seq += 1
        record = MergeRecord(
            merge_id="m-%06d" % self._merge_seq,
            survivor_id=survivor.global_id,
            absorbed_id=absorbed.global_id,
            decided_at=at,
            rule=rule,
            evidence=evidence,
        )
        absorbed.absorbed_into = survivor.global_id
        self._merges[record.merge_id] = record
        if write:
            self._store.append_record("merges", record.to_dict())
        return record

    def unmerge(self, merge_id: str) -> bool:
        """Reverse one merge exactly. False when unknown or already reverted.

        Membership never moved, so clearing the link restores both
        identities and every count derived from them. The reversal is
        itself appended to the store — the audit trail keeps both the
        merge and its undo.
        """
        with self._lock:
            record = self._merges.get(merge_id)
            if record is None or not record.active:
                return False
            absorbed = self._identities.get(record.absorbed_id)
            if absorbed is None:
                return False
            absorbed.absorbed_into = None
            record.active = False
            self._store.append_record("unmerges", {
                "merge_id": merge_id,
                "absorbed_id": record.absorbed_id,
                "absorbed_event_ids": list(absorbed.event_ids),
            })
            return True

    def merges(self) -> List[MergeRecord]:
        return [self._merges[key] for key in sorted(self._merges)]

    # ------------------------------------------------------------------
    # Counting over merged identities
    # ------------------------------------------------------------------
    def counts(self) -> SwarmCounts:
        with self._lock:
            result = SwarmCounts()
            result.active_merges = sum(1 for m in self._merges.values() if m.active)
            result.absorbed_identities = sum(
                1 for i in self._identities.values() if i.absorbed_into is not None
            )
            for identity in self._root_identities():
                events = self._cluster_events(identity)
                if identity.subject_kind == "person":
                    result.persons += 1
                    for zone, episodes in self._violation_episodes(events).items():
                        result.violations_by_zone[zone] = (
                            result.violations_by_zone.get(zone, 0) + episodes
                        )
                elif identity.subject_kind == "vehicle":
                    result.vehicles += 1
                elif identity.subject_kind == SUBJECT_CARTON:
                    result.cartons += 1
                    points = {
                        e.point_id for e in events if e.kind == KIND_CROSSING and e.point_id
                    }
                    for point in points:
                        result.cartons_by_point[point] = (
                            result.cartons_by_point.get(point, 0) + 1
                        )
            return result

    def _violation_episodes(self, events: List[SwarmEvent]) -> Dict[str, int]:
        """Episodes per zone: one count per continuous presence with a violation.

        Zone-tagged sightings count as presence: they bridge what would
        otherwise look like two episodes, matching the design's rule
        that an episode ends only after the person has been out of the
        zone for longer than episode_gap_sec.
        """
        by_zone: Dict[str, List[SwarmEvent]] = {}
        for event in events:
            if event.zone_id:
                by_zone.setdefault(event.zone_id, []).append(event)
        out: Dict[str, int] = {}
        for zone, zone_events in by_zone.items():
            zone_events.sort(key=lambda e: (e.observed_at, e.event_id))
            episodes = 0
            episode_has_violation = False
            previous_at: Optional[float] = None
            for event in zone_events:
                if (
                    previous_at is not None
                    and event.observed_at - previous_at > self._settings.episode_gap_sec
                ):
                    if episode_has_violation:
                        episodes += 1
                    episode_has_violation = False
                if event.kind == "violation":
                    episode_has_violation = True
                previous_at = event.observed_at
            if episode_has_violation:
                episodes += 1
            if episodes:
                out[zone] = episodes
        return out

    # ------------------------------------------------------------------
    # Failover: heartbeats, liveness, reassignment
    # ------------------------------------------------------------------
    def record_heartbeat(
        self, agent_id: str, at: float, camera_ids: Tuple[str, ...] = ()
    ) -> None:
        self._store.record_heartbeat(agent_id, at, tuple(camera_ids))

    def agent_liveness(self, now: float) -> Dict[str, AgentStatus]:
        """Deterministic liveness: a pure function of heartbeats and now."""
        out: Dict[str, AgentStatus] = {}
        for agent_id, (at, camera_ids) in self._store.heartbeats().items():
            out[agent_id] = AgentStatus(
                agent_id=agent_id,
                last_heartbeat=at,
                alive=(now - at) <= self._settings.agent_dead_after_sec,
                camera_ids=camera_ids,
            )
        return out

    def set_assignments(self, assignments: Dict[str, str]) -> None:
        self._store.set_assignments(dict(assignments))

    def assignments(self) -> Dict[str, str]:
        return self._store.assignments()

    def reassignment_plan(self, now: float) -> ReassignmentPlan:
        """Where a dead agent's cameras should go, deterministically.

        Least-loaded live agent wins; ties break on agent id. Cameras
        whose agent has never heartbeated count as orphaned. When no
        agent is alive, every orphan is reported unassigned rather than
        planned onto a dead one.
        """
        current = self.assignments()
        liveness = self.agent_liveness(now)
        live = sorted(a for a, s in liveness.items() if s.alive)
        loads: Dict[str, int] = {agent: 0 for agent in live}
        for agent in current.values():
            if agent in loads:
                loads[agent] += 1
        orphans = sorted(
            camera
            for camera, agent in current.items()
            if agent not in liveness or not liveness[agent].alive
        )
        moves: Dict[str, str] = {}
        unassigned: List[str] = []
        for camera in orphans:
            if not live:
                unassigned.append(camera)
                continue
            target = min(live, key=lambda a: (loads[a], a))
            moves[camera] = target
            loads[target] += 1
        return ReassignmentPlan(moves=moves, unassigned=unassigned)

    def apply_reassignment(self, plan: ReassignmentPlan) -> Dict[str, str]:
        with self._lock:
            updated = self.assignments()
            updated.update(plan.moves)
            self._store.set_assignments(updated)
            return updated

    # ------------------------------------------------------------------
    # Identity graph helpers
    # ------------------------------------------------------------------
    def _resolve(self, global_id: str) -> str:
        seen: Set[str] = set()
        current = global_id
        while True:
            identity = self._identities.get(current)
            if identity is None or identity.absorbed_into is None:
                return current
            if current in seen:  # a link cycle would be a bug; never hang
                return current
            seen.add(current)
            current = identity.absorbed_into

    def _neighbourhood_identities(
        self, camera_id: str, subject_kind: str
    ) -> List[GlobalIdentity]:
        """Root identities with a track on this camera or an overlapping one.

        The only identities a new sighting could possibly merge into —
        the merge rules require a camera relation — so the candidate
        scan stays proportional to a camera's neighbourhood, not to the
        size of the swarm.
        """
        cameras = {camera_id} | self._topology.neighbours(camera_id)
        roots: Dict[str, GlobalIdentity] = {}
        for (cam, _track), global_id in self._track_index.items():
            if cam not in cameras:
                continue
            root = self._identities[self._resolve(global_id)]
            if root.subject_kind == subject_kind:
                roots[root.global_id] = root
        return [roots[key] for key in sorted(roots)]

    def _root_identities(self) -> List[GlobalIdentity]:
        return [
            identity
            for identity in self._identities.values()
            if identity.absorbed_into is None
        ]

    def _cluster_event_ids(self, root: GlobalIdentity) -> List[str]:
        ids: List[str] = []
        for identity in self._identities.values():
            if identity is root or self._resolve(identity.global_id) == root.global_id:
                ids.extend(identity.event_ids)
        return ids

    def _cluster_events(self, root: GlobalIdentity) -> List[SwarmEvent]:
        return [self._events[eid] for eid in self._cluster_event_ids(root)]

    @staticmethod
    def _latest_embedding(events: List[SwarmEvent]) -> Optional[Tuple[float, ...]]:
        embedded = [e for e in events if e.embedding]
        if not embedded:
            return None
        latest = max(embedded, key=lambda e: (e.observed_at, e.event_id))
        return latest.embedding
