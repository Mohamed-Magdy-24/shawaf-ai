import os
import time
import uuid
import logging
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import List, Dict, Optional, Tuple

import numpy as np

from worker.config import WorkerConfig
from worker.tuning import tunable
from worker.decoder import RTSPStreamDecoder, CameraStreamHealthData
from worker.iou_tracker import IoUTracker
from worker.appearance import create_embedder
from worker.clip_recorder import ClipRecorder
from worker.sampler import MultiRateFrameSampler
from worker.inference import ONNXDetector, Detection
from worker.rules import (
    IntrusionRuleEvaluator,
    generate_relative_snapshot_path,
    save_evidence_snapshot,
    check_bbox_intrusion,
)
from worker.ppe_detector import PPEComplianceDetector, PPEViolation
from worker.grpc_client import (
    EdgeIngestionClient,
    create_intrusion_event_request,
    create_ppe_violation_event_request,
)

logger = logging.getLogger(__name__)

from worker.face_engine import FaceEngine
from worker.incident_clip import IncidentClips
from worker.identity import Gallery, IdentityCoordinator, IdentityFlags
from worker.gate_counter import GateCounter, GateLineSource
from worker.safety_rules import FallDetector, FightMonitor, KeepClearMonitor, NearMissMonitor
from worker.factory_rules import (
    SignalVote, active_kinds, ppe_candidates,
    ppe_candidates_from_detections, runnable,
)
from worker.extra_models import ExtraModels, PpeSignalMonitor, VEHICLE_LABELS, load_extra_models
from worker.safety_runtime import SafetyRulesSource, KeepClearSource
from worker.heatmap import HeatmapAccumulator
from worker.zone_timers import ZoneActivityReporter, ZoneTimer
from worker.counting.production import CameraProductionCounter, ProductionWindows, parse_production_lines, parse_window_sec
from worker.counting.snapshot_poster import poster_from_config
from worker.learning.review_producer import LearningReviewProducer, producer_from_config as learning_producer_from_config
from worker.learning.drift import DriftMonitor, monitor_from_config as drift_monitor_from_config
from worker.persons.attribution import PersonAttributor, attributor_from_config as person_attributor_from_config
from worker.persons.dwell import DwellTracker, DwellDoorConfig, parse_dwell_doors, tracker_from_config as dwell_tracker_from_config
from worker.persons.registry import registry_cache_from_config as person_registry_cache_from_config
from worker.persons.tracking import track_relay_from_config
from worker.persons.role_engine import RoleRuleEngine, role_engine_from_config
from worker.persons.roles import PpeObservation
from worker.floor_zones import FloorEvaluation, FloorZoneEvaluator
from worker.zones_sync.client import FloorPlanStore, zones_cache_from_config
from worker.zones_sync.plan import FloorPlan
from worker.swarm.adoption import SwarmBridge, bridge_from_config as swarm_bridge_from_config

# Pipeline decomposition: CameraPipeline keeps orchestration only. The
# collaborators below own the responsibilities it used to carry itself —
# zone state (zone_presence), identity matching (person_identity),
# evidence capture (evidence_recorder), safety monitors
# (safety_monitors), overlay publishing (overlay_publisher), detector
# runs (detection_runner) and violation event emission
# (violation_events). The names imported above that the pipeline no
# longer uses directly stay importable from this module, as they were
# before the decomposition.
from worker.zone_presence import ZonePresence
from worker.person_identity import IdentityBook, PersonIdentity, identity_fields, is_violating, role_of
from worker.evidence_recorder import EvidenceRecorder
from worker.safety_monitors import SafetyMonitors
from worker.overlay_publisher import OverlayPublisher
from worker.detection_runner import DetectionRunner
from worker.violation_events import ViolationEvents


class CameraPipeline:
    """
    Individual camera inference pipeline.
    Combines direct video decoding, multi-rate frame sampling, ONNX inference,
    intrusion & PPE rule evaluation, snapshot persistence, and gRPC event emission.

    The pipeline orchestrates a set of focused collaborators (see the
    imports above); its public surface — constructor, process_frame,
    get_overlay, set_zone, set_track_hold, start/stop, get_health, and the
    clips/identity/zone attributes other code reads — is unchanged.
    """

    def __init__(
        self,
        camera_id: str,
        rtsp_url: str,
        zone_id: str,
        restricted_polygon: List[Tuple[float, float]],
        config: WorkerConfig,
        detector: ONNXDetector,
        grpc_client: Optional[EdgeIngestionClient] = None,
        ppe_detector: Optional[PPEComplianceDetector] = None,
        identity: Optional[IdentityCoordinator] = None,
        incident_clips: Optional[IncidentClips] = None,
        zone_reporter: Optional[ZoneActivityReporter] = None,
        heat_reporter: Optional[ZoneActivityReporter] = None,
        gate_reporter: Optional[ZoneActivityReporter] = None,
        gate_source: Optional[GateLineSource] = None,
        safety_reporter: Optional[ZoneActivityReporter] = None,
        safety_source: Optional[SafetyRulesSource] = None,
        keep_clear_source: Optional[KeepClearSource] = None,
        extra_models: Optional[ExtraModels] = None,
        capability_reporter: Optional[ZoneActivityReporter] = None,
        production_counter: Optional[CameraProductionCounter] = None,
        production_windows: Optional[ProductionWindows] = None,
        learning_producer: Optional[LearningReviewProducer] = None,
        person_attributor: Optional[PersonAttributor] = None,
        floor_zones: Optional[FloorZoneEvaluator] = None,
        swarm_feed: Optional[SwarmBridge] = None,
        drift_monitor: Optional[DriftMonitor] = None,
        role_engine: Optional[RoleRuleEngine] = None
    ):
        if not config.site_id:
            raise ValueError('worker has no site; a pipeline cannot start without one')
        self.camera_id = camera_id
        self.rtsp_url = rtsp_url
        self.config = config
        self.detector = detector
        self.grpc_client = grpc_client
        self._identity_book = IdentityBook(identity)

        # Decoders & Samplers
        self.decoder = RTSPStreamDecoder(
            camera_id=camera_id,
            rtsp_url=rtsp_url,
            ffmpeg_bin=config.ffmpeg_bin
        )
        self.sampler = MultiRateFrameSampler({
            "intrusion": config.sample_rate_fps,     # default 5 FPS, measured 33 ms per frame on one CPU core
            "ppe": config.ppe_sample_rate_fps,       # 0.5 FPS
            "ppe_model": config.ppe_sample_rate_fps,  # same pace for the pretrained helmet and vest model
            "factory_model": config.ppe_sample_rate_fps,  # and for the factory violation detector
        })

        # Rule Evaluators
        self.intrusion_evaluator = IntrusionRuleEvaluator(
            site_id=config.site_id,
            camera_id=camera_id,
            zone_id=zone_id,
            polygon=[],
            cooldown_sec=config.cooldown_sec,
            min_gap_sec=min(tunable("INTRUSION_MIN_GAP_SEC", 10.0), config.cooldown_sec),
        )
        self._evidence = EvidenceRecorder(camera_id, config, incident_clips)

        self.ppe_compliance = ppe_detector or PPEComplianceDetector(
            site_id=config.site_id,
            camera_id=camera_id,
            cooldown_sec=config.cooldown_sec
        )

        self._running = False
        self._thread: Optional[threading.Thread] = None
        self._sample_fps = config.sample_rate_fps
        self.incident_clips = incident_clips
        self.zone_reporter = zone_reporter
        self.heat_reporter = heat_reporter
        self.gate_reporter = gate_reporter
        self.gate_source = gate_source
        self.safety_reporter = safety_reporter
        self.safety_source = safety_source
        self.extra_models = extra_models
        self.capability_reporter = capability_reporter
        self.keep_clear_source = keep_clear_source
        # Production counting: None unless this camera is configured as a
        # count point (PRODUCTION_LINES_JSON). The counter is fed in _detect;
        # the shared windows object is polled per frame in process_frame.
        self.production_counter = production_counter
        self.production_windows = production_windows
        # Governed self-learning (design doc s.6): the supervisor's shared
        # review producer, or None. observe() is a no-op unless the feature
        # is enabled in config, so a default deployment behaves as before.
        self.learning_producer = learning_producer
        # Governed person identity (PERSON_IDENTITY_AND_REPORTS): the
        # supervisor's shared attributor, or None. ViolationEvents
        # consults it once per emitted violation, on the evidence frame,
        # and it is a no-op unless PERSONS_ENABLED is set and face models
        # are installed — a default deployment behaves exactly as before.
        self.person_attributor = person_attributor
        # Zone Engine v2 live adoption: the supervisor's per-camera floor
        # evaluator, or None. When present AND active for this camera
        # (synced plan + usable calibration), the intrusion step below
        # evaluates tracked people on the floor plane instead of the
        # legacy image-space polygon; when absent or inactive the frame
        # path is exactly the pre-adoption one.
        self.floor_zones = floor_zones
        # Edge-agent swarm (design doc s.5): the supervisor's shared
        # coordinator bridge, or None. Fed first sightings from _detect
        # and violations from the event emitter; the bridge never raises,
        # so a default deployment behaves exactly as before.
        self._swarm_feed = swarm_feed
        # Drift watch (design doc s.6): the supervisor's shared drift
        # monitor, or None. The detection runner feeds it every frame's
        # confidences; it is None unless LEARNING_DRIFT_ENABLED is set,
        # so a default deployment behaves exactly as before.
        self.drift_monitor = drift_monitor
        # Role-based rules (ROLE_BASED_RULES): the supervisor's shared
        # engine, or None. Fed confirmed floor-zone entries and PPE
        # candidates; shadow counts would-be outcomes, enforce emits
        # role violations + unknown alerts and owns the floor
        # intrusion emission (legacy path suppressed then, only then).
        self.role_engine = role_engine
        self._vehicles: List[Detection] = []
        self._latest_people: List[Detection] = []

        # Collaborators (pipeline decomposition). Wiring only — each one
        # owns the behaviour its module documents.
        self._zone_presence = ZonePresence(camera_id, zone_id, restricted_polygon, zone_reporter)
        self._person_identity = PersonIdentity(camera_id, self._identity_book, self._follow_incident)
        self._safety = SafetyMonitors(
            camera_id, extra_models, safety_source, safety_reporter, capability_reporter,
            keep_clear_source, self.sampler, detector,
            suppressed_kinds=self._role_owned_factory_kinds,
        )
        self._overlay_pub = OverlayPublisher(
            camera_id, self._zone_presence, self._person_identity, self._safety,
            self.intrusion_evaluator, heat_reporter, gate_reporter, gate_source,
        )
        self._runner = DetectionRunner(
            camera_id, detector, config.sample_rate_fps,
            production_counter=production_counter,
            learning_producer=learning_producer,
            drift_monitor=drift_monitor,
            review_snapshot_saver=self._evidence.save_review_snapshot,
        )
        self._events = ViolationEvents(
            camera_id, config, detector, grpc_client,
            self._evidence, self._person_identity, self._zone_presence,
            person_attributor=person_attributor,
            swarm_feed=swarm_feed,
        )
        if self.role_engine is not None:
            # Role violations / unknown alerts save evidence through
            # the same snapshot+clip path as legacy violations.
            self.role_engine.register_evidence_saver(
                camera_id, self._events.save_role_evidence)

    # -- Shared state, exposed as attributes as before the decomposition --

    def _book(self) -> IdentityBook:
        book = self.__dict__.get("_identity_book")
        if book is None:
            book = IdentityBook()
            self.__dict__["_identity_book"] = book
        return book

    @property
    def identity(self) -> Optional[IdentityCoordinator]:
        return self._book().coordinator

    @identity.setter
    def identity(self, value: Optional[IdentityCoordinator]) -> None:
        self._book().coordinator = value

    @property
    def _who(self) -> dict:
        return self._book().who

    @_who.setter
    def _who(self, value: dict) -> None:
        self._book().who = value

    @property
    def _first_seen(self) -> dict:
        return self._book().first_seen

    @_first_seen.setter
    def _first_seen(self, value: dict) -> None:
        self._book().first_seen = value

    @property
    def zone_id(self) -> str:
        return self._zone_presence.zone_id

    @zone_id.setter
    def zone_id(self, value: str) -> None:
        self._zone_presence.zone_id = value

    @property
    def restricted_polygon(self) -> List[Tuple[float, float]]:
        return self._zone_presence.polygon

    @restricted_polygon.setter
    def restricted_polygon(self, value) -> None:
        self._zone_presence.polygon = [tuple(pt) for pt in (value or [])]

    @property
    def clips(self) -> ClipRecorder:
        return self._evidence.clips

    @property
    def tracker(self) -> IoUTracker:
        return self._runner.tracker

    # -- Zone --

    def set_zone(self, polygon, zone_id: Optional[str] = None) -> None:
        """Replaces the restricted zone while the camera keeps running. Empty clears it."""
        self._zone_presence.set_zone(polygon, zone_id)
        if zone_id is not None:
            self.intrusion_evaluator.zone_id = zone_id

    def _finish_zone_timer(self) -> None:
        self._zone_presence.finish()

    def _pixel_zone(self, w: int, h: int):
        return self._zone_presence.pixel_zone(w, h)

    # -- Identity (thin delegates to the person_identity collaborator) --

    def _role_of(self, track_id: int, now: float) -> str:
        return role_of(self._book(), track_id, now)

    def _identity_fields(self, track_id: int) -> dict:
        return identity_fields(self._book(), track_id)

    def _is_violating(self, track_id: int, alerted: set) -> bool:
        return is_violating(self._book(), track_id, alerted)

    def _lead_for(self, dets) -> Tuple[str, float]:
        return self._person_identity.lead_for(dets)

    def _follow_incident(self, journey_id: int, now: float) -> None:
        self._evidence.follow_incident(self.identity, journey_id, now)

    def _register_violation_segment(self, dets, clip_rel: str) -> None:
        self._evidence.register_violation_segment(self.identity, self._who, dets, clip_rel)

    # -- Role rules (ROLE_BASED_RULES) --

    def _role_owned_factory_kinds(self):
        """Factory kinds the role engine owns while enforcing.

        Head-cover / face-mask become per-person role judgments in
        enforce; the camera-level signal would double-report them.
        Shadow/off keep the legacy signal exactly as before.
        """
        if self.role_engine is not None and self.role_engine.enforcing:
            return {"head_cover", "face_mask"}
        return set()

    def _feed_ppe_candidates(self, candidates, frame, now_mono: float) -> None:
        """Feed (person, {dimension: missing}) candidates to the engine.

        Zone context comes from confirmed floor membership; a person
        in no drawn zone still feeds with an empty zone (identified:
        PPE-by-place does not bite; unknown: the alert is the point).
        One candidate per zone the person stands in.
        """
        if self.role_engine is None or not candidates:
            return
        wall_local = datetime.now().astimezone()
        for person, missing in candidates:
            observation = PpeObservation(
                missing_mask=True if missing.get("mask") else None,
                missing_hairnet=True if missing.get("hairnet") else None,
            )
            zones = []
            if self.floor_zones is not None:
                try:
                    zones = self.floor_zones.zones_for(int(person.track_id))
                except Exception as e:
                    logger.error("PPE zone lookup failed: %s", e)
            if not zones:
                self.role_engine.observe_ppe_candidate(
                    self.camera_id, person, "", "", "", observation,
                    frame, wall_local, now_mono,
                )
            for zone in zones:
                self.role_engine.observe_ppe_candidate(
                    self.camera_id, person, zone.zone_id, zone.zone_name,
                    zone.zone_type, observation, frame, wall_local, now_mono,
                )

    # -- Floor-plane zones (Zone Engine v2) --

    def _evaluate_floor(self, detections: List[Detection], now_mono: float) -> Optional[FloorEvaluation]:
        """
        Runs the floor-plane evaluation for this frame, or returns None
        when zones v2 is not in charge of this camera (no evaluator
        wired, or the evaluator is inactive: no synced plan yet, an
        empty plan, or no usable calibration for this camera) — the
        caller then falls back to the legacy image-space evaluation,
        unchanged. Zone and door events are logged here; the door
        events have already reached the evaluator's sink (the dwell
        tracker) inside `evaluate`.
        """
        if self.floor_zones is None:
            return None
        people = [d for d in detections if "person" in d.label.lower() and d.track_id >= 0]
        result = self.floor_zones.evaluate(people, now_mono, datetime.now(timezone.utc))
        if not result.active:
            return None
        for event in result.zone_events:
            logger.info(
                "Zone v2: track %s %s zone %s on camera %s",
                event.track_id, event.kind, event.zone_id, self.camera_id,
            )
        for event in result.door_events:
            logger.info(
                "Zone v2: track %s %s at door %s on camera %s%s",
                event.track_id, event.kind, event.door_id, self.camera_id,
                " (tailgate)" if event.tailgate else "",
            )
        return result

    # -- Detection & overlay --

    def _detect(self, frame: np.ndarray) -> List[Detection]:
        """Runs the detector, gives each person a track id and publishes the live overlay."""
        detections, people, self._vehicles = self._runner.detect(frame)
        self._latest_people = list(people)
        self._person_identity.observe(frame, people)
        if self._swarm_feed is not None:
            # First sightings only (the bridge tracks generations), so
            # this costs one embedding per new track, not per frame.
            self._swarm_feed.observe_camera(self.camera_id, frame, people, self._vehicles)
        h, w = frame.shape[:2]
        self._publish_overlay(people, w, h)
        return detections

    def _save_review_snapshot(self, item_id: str, detection, frame) -> str:
        return self._evidence.save_review_snapshot(item_id, detection, frame)

    def _publish_overlay(self, people: List[Detection], w: int, h: int) -> None:
        self._overlay_pub.publish(people, self._vehicles, w, h)

    def get_overlay(self) -> Optional[dict]:
        """Latest real detections for this camera, or None before the first inferred frame."""
        return self._overlay_pub.get_overlay()

    def set_track_hold(self, seconds: float) -> None:
        """How long a person can vanish (occlusion, missed detection) and keep the same id. A Settings value."""
        self._runner.set_track_hold(seconds, self._sample_fps)

    # -- Lifecycle --

    def start(self):
        """Starts stream decoder and processing thread."""
        self._running = True
        self.decoder.start()
        self._thread = threading.Thread(target=self._run_loop, daemon=True, name=f"pipe-{self.camera_id}")
        self._thread.start()
        logger.info("Camera pipeline started for [%s]", self.camera_id)

    def process_frame(self, frame: np.ndarray, timestamp_ms: int, now_mono: Optional[float] = None) -> List[str]:
        """
        Processes a single frame through multi-rate samplers and safety rules.
        Returns list of generated event IDs (useful for testing and monitoring).
        """
        if now_mono is None:
            now_mono = time.monotonic()

        if self.production_windows is not None:
            # Close a production accounting window when its cadence elapsed.
            # Cheap when not due; the shared object closes under a lock, so
            # exactly one camera performs the close per window.
            self.production_windows.poll(now_mono, datetime.now(timezone.utc))

        generated_events: List[str] = []
        self._evidence.feed(frame, now_mono)
        cached_detections: Optional[List[Detection]] = None

        # 1. Intrusion Detection Rule (FR-AI-001 @ 2.0 FPS)
        if self.sampler.should_sample("intrusion", now_mono):
            if cached_detections is None:
                cached_detections = self._detect(frame)

            fh, fw = frame.shape[:2]
            self.intrusion_evaluator.polygon = self._pixel_zone(fw, fh)
            floor = self._evaluate_floor(cached_detections, now_mono)
            if floor is not None and self.role_engine is not None:
                # Role rules: confirmed entries/exits for every zone
                # type, identified once per episode; shadow counts,
                # enforce emits. Local wall time: matrix schedules
                # are operator-local (spec s.2.5); the engine never
                # raises into this loop.
                wall_local = datetime.now().astimezone()
                for entry in floor.entries:
                    self.role_engine.observe_entry(
                        self.camera_id, entry.person, entry.zone_id,
                        entry.zone_name, entry.zone_type, frame,
                        wall_local, now_mono,
                    )
                for exit_ in floor.exits:
                    self.role_engine.observe_exit(
                        self.camera_id,
                        int(getattr(exit_.person, "track_id", -1)),
                        exit_.zone_id, now_mono,
                    )
                people = [d for d in cached_detections
                          if "person" in d.label.lower() and d.track_id >= 0]
                # Dwell-door entries: identify at entry (slice 6) so
                # the stay can be judged against the role limit when
                # it closes. Door crossings only — nothing sees inside.
                by_track = {d.track_id: d for d in people}
                for event in floor.door_events:
                    if event.kind == "entry" and event.track_id in by_track:
                        self.role_engine.observe_dwell_entry(
                            self.camera_id, event.door_id,
                            by_track[event.track_id], frame,
                            wall_local, now_mono,
                        )
                self.role_engine.observe_people(
                    self.camera_id, people, frame, wall_local, now_mono
                )
                # Main-detector PPE person classes (person_no_mask /
                # person_no_hairnet) are candidates on the same
                # sampled frame; the engine confirms + dedupes.
                self._feed_ppe_candidates(
                    ppe_candidates_from_detections(cached_detections),
                    frame, now_mono,
                )
            if floor is not None:
                # Zone Engine v2 is in charge for this camera: intruders
                # are the people whose entry into a restricted_entry
                # floor zone was confirmed on this frame (one emission
                # per episode), and they take the same emission path.
                intruders = floor.intruders
            elif len(self.restricted_polygon) >= 3:
                # No zone drawn (fewer than 3 points) means no intrusion alerts at all.
                intruders = self.intrusion_evaluator.evaluate(cached_detections, now_mono)
            else:
                intruders = []
            if intruders and not (
                floor is not None
                and self.role_engine is not None
                and self.role_engine.enforcing
            ):
                # In enforce the role path owns floor-zone entries:
                # denied entries already emitted as role violations,
                # allowed entries (management) and unknowns must not
                # also fire the legacy restricted-entry event. Shadow
                # and off keep the legacy emission byte-for-byte.
                event_id = self._events.emit_intrusion(frame, intruders, timestamp_ms, now_mono)
                generated_events.append(event_id)
            if self._evidence.recording:
                occupied = floor.occupied if floor is not None else self.intrusion_evaluator.occupied(now_mono)
                self._evidence.tick_intrusion(now_mono, occupied)

        # 2a. Pretrained helmet and vest model (only when its files are installed and the site switched the rule on)
        self._safety.run_ppe_model(frame, now_mono)

        # 2b. Factory violation detector (head cover, face mask, smoking, fire and smoke, helmet and vest).
        # Sampled slowly and only when the site switched a rule on that this model is trained for.
        factory_dets = self._safety.run_factory_model(frame, now_mono)
        if factory_dets and self.role_engine is not None:
            # Attach missing mask/hairnet boxes to tracked people:
            # the PPE candidate source role rules judge (s.3.2).
            self._feed_ppe_candidates(
                ppe_candidates(factory_dets, self._latest_people),
                frame, now_mono,
            )

        # 2. PPE Compliance Rule (FR-AI-002 @ 0.5 FPS)
        if getattr(self.detector, "supports_ppe", False) and self.sampler.should_sample("ppe", now_mono):
            if cached_detections is None:
                cached_detections = self._detect(frame)

            violations = self.ppe_compliance.evaluate(cached_detections, now_mono)
            for v in violations:
                event_id = self._events.emit_ppe(frame, v, timestamp_ms, now_mono)
                generated_events.append(event_id)

        # Helmet and vest clips end on their own (the intrusion tick only runs while intrusion is sampled).
        self._evidence.housekeep(now_mono, self.intrusion_evaluator.occupied)

        return generated_events

    def _run_loop(self):
        while self._running:
            item = self.decoder.get_latest_frame(timeout=0.2)
            if item is None:
                continue

            frame, timestamp_ms = item
            try:
                self.process_frame(frame, timestamp_ms)
            except Exception as e:
                logger.error("Error processing frame for camera %s: %s", self.camera_id, e)

    def get_health(self) -> CameraStreamHealthData:
        return self.decoder.get_health()

    def stop(self):
        self._running = False
        self.decoder.stop()
        if self._thread and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._finish_zone_timer()
        self._overlay_pub.flush()
        self._evidence.finish()
        self._evidence.wait(15)
        logger.info("Camera pipeline stopped for [%s]", self.camera_id)


class AIWorkerSupervisor:
    """
    Supervises multiple CameraPipelines and dispatches periodic gRPC health heartbeats.
    """

    def __init__(self, config: WorkerConfig, detector: ONNXDetector, grpc_client: Optional[EdgeIngestionClient] = None):
        self.config = config
        self.detector = detector
        self.grpc_client = grpc_client
        self.face_engine = FaceEngine()
        self.gallery = Gallery()
        self.identity = IdentityFlags()
        self.coordinator = IdentityCoordinator(self.identity, self.gallery, self.face_engine, embedder=create_embedder())
        self.incident_clips = IncidentClips(config.snapshot_base_dir, config.ffmpeg_bin)
        self.coordinator.on_close.append(self._close_incident_clips)
        # The five frame-path reporters spool durably (worker/zone_timers.py:
        # submit() never posts inline; a background flusher delivers), one
        # spool directory per stream under a reporters-spool root beside
        # the evidence snapshots.
        reporter_spool_root = ""
        if config.snapshot_base_dir:
            reporter_spool_root = os.path.join(
                os.path.dirname(os.path.abspath(config.snapshot_base_dir)), "reporters-spool"
            )

        def _reporter_spool(slug: str) -> str:
            return os.path.join(reporter_spool_root, slug) if reporter_spool_root else ""

        self.zone_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, spool_dir=_reporter_spool("zone-activity"))
        self.heat_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/heatmap", spool_dir=_reporter_spool("heatmap"))
        self.gate_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/gate-crossings", spool_dir=_reporter_spool("gate-crossings"))
        self.safety_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/safety-signals", spool_dir=_reporter_spool("safety-signals"))
        self.safety_source = SafetyRulesSource(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id)
        self.extra_models = load_extra_models()
        self.capability_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/safety-capabilities", max_queue=2, spool_dir=_reporter_spool("safety-capabilities"))
        # Production counting (design doc s.4): one poster per worker, built
        # exactly like the other edge reporters (disabled-safe: with no
        # EDGED_HTTP_ADDR/token it simply never enables, and the windows
        # object then closes windows locally, figures to the log). The whole
        # feature is off unless PRODUCTION_LINES_JSON configures count lines.
        self.production_poster = poster_from_config(config)
        production_lines = parse_production_lines(config.production_lines_json)
        # Per-camera floor evaluators by camera id, registered as
        # pipelines are created; the swarm bridge's floor-point provider
        # reads the registry (see _swarm_floor_point). Stays empty
        # unless zones v2 builds evaluators.
        self._floor_evaluators: Dict[str, FloorZoneEvaluator] = {}
        # Edge-agent swarm (design doc s.5): one coordinator bridge per
        # worker, shared by every camera pipeline. None unless
        # SWARM_ENABLED is set and a topology is configured; the bridge
        # shares the identity coordinator's appearance embedder (embed()
        # is a pure function of the crop) and feeds the production
        # windows their deduplicated carton figure through the counting
        # package's seams. Built before the windows so both can be wired
        # in one place.
        self.swarm_bridge = swarm_bridge_from_config(
            config, embedder=self.coordinator.embedder, lines_by_camera=production_lines,
            floor_point=self._swarm_floor_point,
        )
        self.production_windows = ProductionWindows(
            self.production_poster,
            production_lines,
            window_sec=parse_window_sec(config.production_window_sec),
            crossing_listener=self.swarm_bridge.note_crossing if self.swarm_bridge is not None else None,
            carton_counts=self.swarm_bridge if self.swarm_bridge is not None else None,
        )
        # Governed self-learning (design doc s.6): one review producer per
        # worker, shared by every camera pipeline (dedupe is keyed by
        # camera). Off unless LEARNING_REVIEW_ENABLED is set; its poster
        # spools durably and delivers to edged's learning ingestion
        # endpoint (see worker.learning.review_poster).
        self.learning_producer = learning_producer_from_config(
            config, labels=list(getattr(detector, "labels", None) or [])
        )
        # Drift watch (design doc s.6): one monitor per worker, shared
        # by every camera pipeline (its trackers are keyed by camera).
        # None unless LEARNING_DRIFT_ENABLED is set — the pipelines then
        # hold None and the detection path is exactly the pre-wiring
        # one. Shutdown needs no flush: the monitor's poster spools
        # every flag durably before queueing it and delivers on its own
        # thread, so an undelivered flag is reloaded from the spool on
        # the next start.
        self.drift_monitor = (
            drift_monitor_from_config(config)
            if getattr(config, "learning_drift_enabled", False) else None
        )
        # Governed person identity (PERSON_IDENTITY_AND_REPORTS): one
        # registry + cache + attributor per worker, shared by every
        # camera pipeline. All three are inert unless PERSONS_ENABLED is
        # set: the cache is None (no sync thread, nothing fetched), the
        # attributor no-ops, and the registry it reads stays empty. The
        # dwell tracker is likewise inert until PERSONS_DWELL_ENABLED
        # and the zones_v2 door feed (its caller) are in place.
        self.person_registry_cache = person_registry_cache_from_config(config)
        self.person_registry = (
            self.person_registry_cache.registry if self.person_registry_cache is not None else None
        )
        # When the cache exists the attributor reads the registry it
        # maintains; otherwise the builder gives the (disabled)
        # attributor a private registry nothing ever fills.
        # Role rules share the attributor's face embedder (one ONNX
        # session per worker); it is only built here when the feature
        # is on, so a default deployment is exactly as before.
        shared_embedder = None
        if getattr(config, "role_rules_enabled", False) and self.person_registry is not None:
            from worker.persons.face_embedder import create_face_embedder
            from worker.persons.quality import quality_from_config

            shared_embedder = create_face_embedder(
                getattr(config, "persons_face_model_dir", "") or "",
                quality_from_config(config),
            )
        self.person_attributor = person_attributor_from_config(
            config, registry=self.person_registry, embedder=shared_embedder
        )
        # Role-based rules engine: None unless ROLE_RULES_ENABLED
        # and PERSONS_ENABLED are both set (the builder enforces it).
        self.role_engine = role_engine_from_config(
            config, registry=self.person_registry, embedder=shared_embedder
        )
        self.dwell_tracker: DwellTracker = dwell_tracker_from_config(config)
        # Dwell role limits (slice 6): the tracker asks the role
        # engine to judge each closed stay against the entrant's
        # role. No engine = legacy door-threshold episodes exactly.
        if self.role_engine is not None:
            self.dwell_tracker.set_role_verdict(self.role_engine.dwell_verdict)
        # Designated-person tracking relay: polls the backend for the
        # site's live designation and drives the swarm coordinator;
        # sightings flow back through its poster. Inert (None) unless
        # persons are enabled AND a swarm bridge — hence a coordinator
        # — exists for designations to land on.
        self.track_relay = track_relay_from_config(
            config,
            coordinator=self.swarm_bridge.coordinator if self.swarm_bridge is not None else None,
        )
        # Zone Engine v2 live adoption: one floor-plan store + sync per
        # worker, shared by every camera pipeline. Both are inert
        # unless ZONES_V2_ENABLED is set (the cache builder returns
        # None): no sync thread, nothing fetched, no evaluator built,
        # and every camera keeps the legacy image-space zone path. The
        # dwell tracker's door set starts as the PERSONS_DWELL_DOORS_JSON
        # configuration; each applied plan then merges in the doors the
        # operator marked kind=dwell on the floor map (see
        # _on_floor_plan_swap).
        self._dwell_config_doors = parse_dwell_doors(config.persons_dwell_doors_json or "")
        self.zones_store = FloorPlanStore()
        self.zones_cache = zones_cache_from_config(
            config,
            store=self.zones_store,
            camera_ids=lambda: list(self.pipelines),
            on_swap=self._on_floor_plan_swap,
        )
        self.pipelines: Dict[str, CameraPipeline] = {}
        self.track_hold_sec = 1.5  # replaced by the Settings value once edged pushes it
        self._running = False
        self._heartbeat_thread: Optional[threading.Thread] = None
        self._swarm_thread: Optional[threading.Thread] = None

    def _on_floor_plan_swap(self, plan: FloorPlan) -> None:
        """Hands the plan's dwell-kind doors to the dwell tracker.

        The tracker's set becomes the JSON-configured doors merged
        with the plan's dwell doors (the plan wins per door id: the
        floor map is where the operator marks doors now). A dwell door
        without a positive threshold never qualifies — the same rule
        the backend enforces on write. Runs on the sync thread; the
        tracker only swaps a dict.
        """
        derived: Dict[str, DwellDoorConfig] = {}
        for spec in plan.doors:
            door_config = spec.dwell_door_config()
            if door_config is not None:
                derived[spec.door_id] = door_config
        if derived:
            self.dwell_tracker.set_doors({**self._dwell_config_doors, **derived})

    def _feed_dwell(self, event, wall_at: datetime) -> None:
        """The door-event sink every camera evaluator feeds: the dwell tracker.

        The tracker itself decides what matters (dwell doors only,
        entry/exit only, nothing while disabled); approaches and
        loitering pass through it as the no-ops they are.
        """
        self.dwell_tracker.observe(event, wall_at)

    def _swarm_floor_point(self, camera_id: str, detection):
        """The swarm bridge's floor-point provider.

        Routes one detection to its camera's floor evaluator and
        returns the evaluator's projection. None whenever the camera
        has no evaluator (zones v2 off) — and the evaluator itself
        returns None when the camera is uncalibrated — so the bridge
        then emits the sighting without a floor position, exactly as
        before this wiring existed.
        """
        evaluator = self._floor_evaluators.get(camera_id)
        if evaluator is None:
            return None
        return evaluator.floor_point_for(detection)

    def add_camera_pipeline(
        self,
        camera_id: str,
        rtsp_url: str,
        zone_id: str,
        polygon: List[Tuple[float, float]]
    ) -> CameraPipeline:
        pipe = CameraPipeline(
            camera_id=camera_id,
            rtsp_url=rtsp_url,
            zone_id=zone_id,
            restricted_polygon=polygon,
            config=self.config,
            detector=self.detector,
            grpc_client=self.grpc_client,
            identity=self.coordinator,
            incident_clips=self.incident_clips,
            zone_reporter=self.zone_reporter,
            heat_reporter=self.heat_reporter,
            gate_reporter=self.gate_reporter,
            safety_reporter=self.safety_reporter,
            safety_source=self.safety_source,
            extra_models=self.extra_models,
            capability_reporter=self.capability_reporter,
            production_counter=self.production_windows.counter_for(camera_id),
            production_windows=self.production_windows,
            learning_producer=self.learning_producer,
            person_attributor=self.person_attributor,
            floor_zones=(
                FloorZoneEvaluator(camera_id, self.zones_store, door_event_sink=self._feed_dwell)
                if self.zones_cache is not None else None
            ),
            swarm_feed=self.swarm_bridge,
            drift_monitor=self.drift_monitor,
            role_engine=self.role_engine,
            keep_clear_source=KeepClearSource(os.getenv("EDGED_HTTP_ADDR", ""), self.config.shared_secret_token, lambda: self.config.site_id, camera_id),
            gate_source=GateLineSource(os.getenv("EDGED_HTTP_ADDR", ""), self.config.shared_secret_token, lambda: self.config.site_id, camera_id)
        )
        if pipe.floor_zones is not None:
            self._floor_evaluators[camera_id] = pipe.floor_zones
        pipe.set_track_hold(self.track_hold_sec)
        self.pipelines[camera_id] = pipe
        return pipe

    def _close_incident_clips(self, inc) -> None:
        """Finish every camera's segment, then join them into the incident's single clip."""
        def work():
            pipes = [p for p in list(self.pipelines.values()) if p.camera_id in inc.cameras]
            for pipe in pipes:
                pipe.clips.finish()
            for pipe in pipes:
                pipe.clips.wait()
            try:
                inc.clip_rel = self.incident_clips.assemble(self.config.site_id, inc.uid)
            finally:
                inc.finalised = True
        threading.Thread(target=work, daemon=True, name="incident-clip").start()

    def start(self):
        self._running = True
        if self.person_registry_cache is not None:
            self.person_registry_cache.start()
        if self.track_relay is not None:
            self.track_relay.start()
        if self.role_engine is not None:
            self.role_engine.start()
        if self.zones_cache is not None:
            self.zones_cache.start()
        for pipe in list(self.pipelines.values()):
            pipe.start()

        if self.grpc_client:
            self._heartbeat_thread = threading.Thread(target=self._heartbeat_loop, daemon=True, name="heartbeat-supervisor")
            self._heartbeat_thread.start()

        if self.swarm_bridge is not None:
            # The coordinator's failover clock (design doc s.5.4):
            # heartbeat every heartbeat_interval_sec, independent of the
            # gRPC heartbeat above — liveness in the shared store is what
            # a replacement agent reads, gRPC or not.
            self._swarm_thread = threading.Thread(target=self._swarm_loop, daemon=True, name="swarm-supervisor")
            self._swarm_thread.start()

        logger.info("AIWorkerSupervisor started with %d camera pipelines.", len(self.pipelines))

    def _swarm_loop(self):
        while self._running:
            self.swarm_bridge.tick(time.time(), tuple(self.pipelines.keys()))
            time.sleep(self.swarm_bridge.heartbeat_interval_sec)

    def _heartbeat_loop(self):
        while self._running:
            health_list = [p.get_health() for p in list(self.pipelines.values())]
            if self.grpc_client and self.config.site_id:
                self.grpc_client.send_heartbeat(
                    worker_id=self.config.worker_id,
                    site_id=self.config.site_id,
                    streams=health_list
                )
            time.sleep(self.config.heartbeat_interval_sec)

    def stop(self):
        self._running = False
        for pipe in list(self.pipelines.values()):
            pipe.stop()
        # Hand off the final, partial production window rather than losing
        # the counts measured since the last cadence close.
        try:
            self.production_windows.close(time.monotonic(), datetime.now(timezone.utc))
        except Exception as e:
            logger.error("Failed to close the final production window: %s", e)
        # Best-effort final delivery of queued review items; whatever is
        # left stays in the spool and is reloaded on the next start.
        try:
            self.learning_producer.flush()
        except Exception as e:
            logger.error("Failed to flush learning review items: %s", e)
        # Background reporters and the production poster: stop their
        # flusher threads and give everything still queued — including
        # the final production window closed above and the pipelines'
        # final zone/heatmap/gate batches — one last delivery attempt.
        # Whatever remains stays spooled for the next start.
        try:
            self.production_poster.stop()
        except Exception as e:
            logger.error("Failed to stop the production poster: %s", e)
        for reporter in (self.zone_reporter, self.heat_reporter, self.gate_reporter,
                         self.safety_reporter, self.capability_reporter):
            try:
                reporter.stop()
            except Exception as e:
                logger.error("Failed to stop an edge reporter: %s", e)
        # Person identity shutdown: stop the registry sync, close any
        # dwell episodes still open (they are delivered as "shutdown"),
        # and give both persons posters their final delivery attempt;
        # whatever remains stays spooled for the next start.
        if self.person_registry_cache is not None:
            try:
                self.person_registry_cache.stop()
            except Exception as e:
                logger.error("Failed to stop the person registry sync: %s", e)
        if self.track_relay is not None:
            try:
                self.track_relay.stop()
            except Exception as e:
                logger.error("Failed to stop the track designation relay: %s", e)
        if self.role_engine is not None:
            try:
                self.role_engine.stop()
            except Exception as e:
                logger.error("Failed to stop the role-rule engine: %s", e)
        if self.zones_cache is not None:
            try:
                self.zones_cache.stop()
            except Exception as e:
                logger.error("Failed to stop the floor plan sync: %s", e)
        try:
            self.dwell_tracker.close_all(datetime.now(timezone.utc))
            self.dwell_tracker.stop()
        except Exception as e:
            logger.error("Failed to close dwell episodes: %s", e)
        try:
            self.person_attributor.stop()
        except Exception as e:
            logger.error("Failed to stop the person attributor: %s", e)
        if self._heartbeat_thread and self._heartbeat_thread.is_alive():
            self._heartbeat_thread.join(timeout=2)
        if self._swarm_thread and self._swarm_thread.is_alive():
            self._swarm_thread.join(timeout=2)
        if self.grpc_client:
            self.grpc_client.close()
        logger.info("AIWorkerSupervisor shutdown complete.")
