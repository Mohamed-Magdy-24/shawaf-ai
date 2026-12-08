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
from worker.factory_rules import SignalVote, active_kinds, runnable
from worker.extra_models import ExtraModels, PpeSignalMonitor, VEHICLE_LABELS, load_extra_models
from worker.safety_runtime import SafetyRulesSource, KeepClearSource
from worker.heatmap import HeatmapAccumulator
from worker.zone_timers import ZoneActivityReporter, ZoneTimer
from worker.counting.production import CameraProductionCounter, ProductionWindows, parse_production_lines, parse_window_sec
from worker.counting.snapshot_poster import poster_from_config
from worker.learning.review_producer import LearningReviewProducer, producer_from_config as learning_producer_from_config

class CameraPipeline:
    """
    Individual camera inference pipeline.
    Combines direct video decoding, multi-rate frame sampling, ONNX inference,
    intrusion & PPE rule evaluation, snapshot persistence, and gRPC event emission.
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
        learning_producer: Optional[LearningReviewProducer] = None
    ):
        if not config.site_id:
            raise ValueError('worker has no site; a pipeline cannot start without one')
        self.camera_id = camera_id
        self.rtsp_url = rtsp_url
        self.zone_id = zone_id
        # Restricted zone in NORMALISED 0..1 coordinates, drawn by the operator and stored per
        # camera in the database. Empty means no zone: no intrusion alerts are raised.
        self.restricted_polygon = [tuple(pt) for pt in (restricted_polygon or [])]
        self.config = config
        self.detector = detector
        self.grpc_client = grpc_client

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
        self.clips = ClipRecorder(
            base_dir=config.snapshot_base_dir,
            ffmpeg_bin=config.ffmpeg_bin,
            pre_roll_sec=config.clip_pre_roll_sec,
            max_sec=config.clip_max_sec,
            fps=config.clip_fps,
            retention_days=config.clip_retention_days,
        )

        self.ppe_compliance = ppe_detector or PPEComplianceDetector(
            site_id=config.site_id,
            camera_id=camera_id,
            cooldown_sec=config.cooldown_sec
        )

        self._running = False
        self._thread: Optional[threading.Thread] = None
        # A track survives about 1.5 s without a detection, whatever the sample rate.
        self._sample_fps = config.sample_rate_fps
        self.tracker = IoUTracker(max_missed=max(3, round(1.5 * config.sample_rate_fps)))
        self.identity = identity  # None or switched off: the anonymous path below is unchanged
        self._who: dict = {}
        self.incident_clips = incident_clips
        self._incident_open_until = 0.0
        self._ppe_clip_until = 0.0  # keep a helmet/vest clip recording until this monotonic time
        self._overlay: Optional[dict] = None
        self.zone_timer = ZoneTimer()
        self.zone_reporter = zone_reporter
        self.heat_reporter = heat_reporter
        self.heatmap = HeatmapAccumulator()
        self.gate_reporter = gate_reporter
        self.gate_source = gate_source
        self.gate = GateCounter()
        self.safety_reporter = safety_reporter
        self.safety_source = safety_source
        self.fall = FallDetector()
        self.fight = FightMonitor()
        self.near_miss = NearMissMonitor()
        self.extra_models = extra_models
        self.capability_reporter = capability_reporter
        # Production counting: None unless this camera is configured as a
        # count point (PRODUCTION_LINES_JSON). The counter is fed in _detect;
        # the shared windows object is polled per frame in process_frame.
        self.production_counter = production_counter
        self.production_windows = production_windows
        # Governed self-learning (design doc s.6): the supervisor's shared
        # review producer, or None. observe() is a no-op unless the feature
        # is enabled in config, so a default deployment behaves as before.
        self.learning_producer = learning_producer
        self._next_capability = 0.0
        self._ppe_signal = PpeSignalMonitor()
        self._factory_vote = SignalVote()
        self._vehicles: List[Detection] = []
        self.keep_clear_source = keep_clear_source
        self._keep_clear_area = None
        self._keep_clear = None
        self._first_seen: dict = {}  # track id -> monotonic time first seen, to know how long we have looked at someone
        self._overlay_lock = threading.Lock()

    def set_zone(self, polygon, zone_id: Optional[str] = None) -> None:
        """Replaces the restricted zone while the camera keeps running. Empty clears it."""
        self._finish_zone_timer()  # a changed zone starts new timers; the old interval is saved first
        self.restricted_polygon = [tuple(pt) for pt in (polygon or [])]
        if zone_id is not None:
            self.zone_id = zone_id
            self.intrusion_evaluator.zone_id = zone_id

    def _finish_zone_timer(self) -> None:
        now = time.monotonic()
        intervals = self.zone_timer.finish(now, time.time())
        if self.zone_reporter is not None:
            self.zone_reporter.submit(self.camera_id, self.zone_id, intervals)
        self.zone_timer.reset()

    def _role_of(self, track_id: int, now: float) -> str:
        """worker = a face match to an enrolled employee (a lead to confirm). visitor = looked at for a while with
        matching on and an enrolled gallery, and no match. person = we cannot tell (matching off, no enrolled faces, or too early)."""
        who = self._who.get(track_id)
        if who is not None and who.employee_id:
            return "worker"
        idn = self.identity
        if (idn is not None and idn.active and idn.flags.face_matching and idn.engine is not None
                and idn.engine.available and len(idn.gallery) and now - self._first_seen.get(track_id, now) >= 4.0):
            return "visitor"
        return "person"

    def _pixel_zone(self, w: int, h: int):
        return [(x * w, y * h) for x, y in self.restricted_polygon]

    def _detect(self, frame: np.ndarray) -> List[Detection]:
        """Runs the detector, gives each person a track id and publishes the live overlay."""
        detections = self.detector.detect(frame)
        people = [d for d in detections if "person" in d.label.lower()]
        self._vehicles = [d for d in detections if d.label.lower() in VEHICLE_LABELS]
        self.tracker.update(people)
        h, w = frame.shape[:2]
        if self.production_counter is not None:
            # Feed the production count points from the same detector output.
            # The counter tracks items with its own tracker; the people
            # tracker above is untouched.
            self.production_counter.update(time.monotonic(), detections, w, h)
        if self.learning_producer is not None:
            # Feed the review-queue producer from the same finalized
            # detections: uncertain-band and spot-checked items are queued
            # with this frame saved as their evidence snapshot.
            self.learning_producer.observe(
                self.camera_id, "", detections, datetime.now(timezone.utc),
                lambda item_id, det: self._save_review_snapshot(item_id, det, frame),
            )
        self._who = {}
        if self.identity is not None and self.identity.active:
            now = time.monotonic()
            for d in people:
                crop = frame[max(int(d.y1), 0):max(int(d.y2), 0), max(int(d.x1), 0):max(int(d.x2), 0)]
                who = self.identity.observe(self.camera_id, int(d.track_id), crop, now)
                if who is not None:
                    self._who[int(d.track_id)] = who
                    self._follow_incident(who.journey_id, now)
            for inc in self.identity.tick(now):
                logger.info("Incident %s closed (%s)", inc.incident_id, inc.end_reason)
        self._publish_overlay(people, w, h)
        return detections

    def _save_review_snapshot(self, item_id: str, detection, frame) -> str:
        """Persist the frame a queued review item refers to, exactly like
        violation evidence: an annotated JPEG at the evidence-root-relative
        path the item's snapshot_path names (the backend snapshot handler
        serves it from inside the site's tenant folder)."""
        rel_path = generate_relative_snapshot_path(self.config.site_id, item_id)
        save_evidence_snapshot(
            image_bgr=frame,
            base_dir=self.config.snapshot_base_dir,
            rel_path=rel_path,
            detections=[detection]
        )
        return rel_path

    def _publish_overlay(self, people: List[Detection], w: int, h: int) -> None:
        poly = [[min(max(x, 0.0), 1.0), min(max(y, 0.0), 1.0)] for x, y in self.restricted_polygon]
        px_poly = self._pixel_zone(w, h)
        now = time.monotonic()
        has_zone = len(px_poly) >= 3
        in_zone_ids = set()
        for d in people:
            tid = int(d.track_id)
            self._first_seen.setdefault(tid, now)
            if has_zone and check_bbox_intrusion((d.x1, d.y1, d.x2, d.y2), px_poly):
                in_zone_ids.add(tid)
        if len(self._first_seen) > 500:  # forget tracks that are long gone
            self._first_seen = {t: v for t, v in self._first_seen.items() if now - v < 600 or t in in_zone_ids}
        zone_state = None
        if has_zone:
            self.zone_timer.update(now, time.time(), in_zone_ids)
            zone_state = self.zone_timer.snapshot(now)
            if self.zone_reporter is not None and self.zone_id:
                intervals = self.zone_timer.drain(now)
                if intervals:
                    self.zone_reporter.submit(self.camera_id, self.zone_id, intervals)
        if self.heat_reporter is not None:
            self.heatmap.add(now, [((d.x1 + d.x2) / 2 / w, d.y2 / h) for d in people])
            batch = self.heatmap.take(now)
            if batch:
                self.heat_reporter.submit_payload({"camera_id": self.camera_id, **batch})
        if self.gate_reporter is not None and self.gate_source is not None:
            self.gate_source.poll(now)
            self.gate.set_line(self.gate_source.line)
            self.gate.update(now, {int(d.track_id): ((d.x1 + d.x2) / 2 / w, d.y2 / h) for d in people})
            gb = self.gate.take(now)
            if gb:
                self.gate_reporter.submit_payload({"camera_id": self.camera_id, **gb})
        if self.safety_reporter is not None and self.safety_source is not None:
            self.safety_source.poll(now)
            if self.safety_source.is_on("fall"):
                boxes = {int(d.track_id): (d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in people}
                for _ in self.fall.update(now, boxes):
                    self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": "fall",
                                                         "occurred_at_ms": int(time.time() * 1000)})
            if self.safety_source.is_on("fight"):
                fboxes = {int(d.track_id): (d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in people}
                if self.fight.update(now, fboxes):
                    self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": "fight",
                                                         "occurred_at_ms": int(time.time() * 1000)})
            if self.extra_models is not None and self.capability_reporter is not None and now >= self._next_capability:
                self._next_capability = now + 60.0   # tell the server which model rules this worker can run
                self.capability_reporter.submit_payload({"rules": self.extra_models.capabilities(coco_vehicles=bool(VEHICLE_LABELS & {str(x).lower() for x in (getattr(self.detector, 'labels', None) or [])}))})
            if self.safety_source.is_on("near_miss"):
                pb = [(d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in people]
                vb = [(d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in self._vehicles]
                if self.near_miss.update(now, pb, vb):
                    self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": "near_miss",
                                                         "occurred_at_ms": int(time.time() * 1000)})
            if self.keep_clear_source is not None:
                self.keep_clear_source.poll(now)
                area = self.keep_clear_source.area
                if area != self._keep_clear_area:
                    self._keep_clear_area = area
                    self._keep_clear = KeepClearMonitor(area) if area else None
                if self._keep_clear is not None and self.safety_source.is_on("blocked_exit"):
                    feet = {int(d.track_id): ((d.x1 + d.x2) / 2 / w, d.y2 / h) for d in people}
                    for _ in self._keep_clear.update(now, feet):
                        self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": "blocked_exit",
                                                             "occurred_at_ms": int(time.time() * 1000)})
        alerted = self.intrusion_evaluator.alerted_tracks()
        items = []
        for d in people:
            tid = int(d.track_id)
            items.append({
                "role": self._role_of(tid, now),
                "dwell_sec": self.zone_timer.dwell_of(tid, now) if tid in in_zone_ids else None,
                "x1": min(max(d.x1 / w, 0.0), 1.0), "y1": min(max(d.y1 / h, 0.0), 1.0),
                "x2": min(max(d.x2 / w, 0.0), 1.0), "y2": min(max(d.y2 / h, 0.0), 1.0),
                "label": "person", "confidence": round(float(d.confidence), 3),
                "track_id": int(d.track_id),
                "violating": self._is_violating(int(d.track_id), alerted),
                **self._identity_fields(int(d.track_id)),
                "in_zone": check_bbox_intrusion((d.x1, d.y1, d.x2, d.y2), px_poly) if len(px_poly) >= 3 else False,
            })
        with self._overlay_lock:
            self._overlay = {"captured_at_ms": int(time.time() * 1000), "frame_width": w, "frame_height": h,
                             "zone_id": self.zone_id, "polygon": poly, "detections": items, "zone_timer": zone_state}

    def _follow_incident(self, journey_id: int, now: float) -> None:
        """While the followed person's incident is open, this camera records a segment of it."""
        inc = self.identity.open_incident(journey_id)
        if inc is None or self.incident_clips is None:
            return
        self._incident_open_until = now + 2.0
        if not self.clips.recording:
            rel = self.incident_clips.segment_rel(self.config.site_id, inc.uid, self.camera_id,
                                                  self.incident_clips.count(inc.uid, self.camera_id))
            self.clips.start(rel, time.monotonic())
            self.incident_clips.add(inc.uid, self.camera_id, rel)

    def _register_violation_segment(self, dets, clip_rel: str) -> None:
        if self.identity is None or not self.identity.active or self.incident_clips is None:
            return
        for d in dets:
            who = self._who.get(int(getattr(d, "track_id", -1)))
            inc = self.identity.open_incident(who.journey_id) if who else None
            if inc:
                self.incident_clips.add(inc.uid, self.camera_id, clip_rel)
                self._incident_open_until = time.monotonic() + 2.0

    def _is_violating(self, track_id: int, alerted: set) -> bool:
        """True while this person raised an alert here, or their journey has an open incident on any camera."""
        if track_id in alerted:
            return True
        who = self._who.get(track_id)
        return bool(who is not None and self.identity is not None and self.identity.open_incident(who.journey_id) is not None)

    def _identity_fields(self, track_id: int) -> dict:
        """Only present while an admin switch is on. A face match is a lead for a person to confirm."""
        who = self._who.get(track_id)
        if who is None:
            return {}
        out = {"journey_id": who.journey_id}
        if who.employee_id:
            out.update({"employee_id": who.employee_id, "identity_confidence": round(float(who.score), 3)})
        return out

    def _lead_for(self, dets) -> Tuple[str, float]:
        """(employee_id, score) of the first matched person, or ("", 0.0). Only a lead to confirm."""
        if self.identity is None or not self.identity.active:
            return "", 0.0
        for d in dets:
            who = self._who.get(int(getattr(d, "track_id", -1)))
            self.identity.violation(self.camera_id, int(getattr(d, "track_id", -1)), time.monotonic())
            if who is not None and who.employee_id:
                return who.employee_id, min(1.0, max(0.0, float(who.score)))  # float rounding can exceed 1
        return "", 0.0

    def get_overlay(self) -> Optional[dict]:
        """Latest real detections for this camera, or None before the first inferred frame."""
        with self._overlay_lock:
            if self._overlay is None:
                return None
            out = dict(self._overlay)
        out["age_ms"] = max(0, int(time.time() * 1000) - out["captured_at_ms"])
        return out

    def set_track_hold(self, seconds: float) -> None:
        """How long a person can vanish (occlusion, missed detection) and keep the same id. A Settings value."""
        self.tracker.max_missed = max(1, round(float(seconds) * self._sample_fps))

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
        self.clips.feed(frame, now_mono)
        cached_detections: Optional[List[Detection]] = None

        # 1. Intrusion Detection Rule (FR-AI-001 @ 2.0 FPS)
        if self.sampler.should_sample("intrusion", now_mono):
            if cached_detections is None:
                cached_detections = self._detect(frame)

            fh, fw = frame.shape[:2]
            self.intrusion_evaluator.polygon = self._pixel_zone(fw, fh)
            # No zone drawn (fewer than 3 points) means no intrusion alerts at all.
            intruders = self.intrusion_evaluator.evaluate(cached_detections, now_mono) if len(self.restricted_polygon) >= 3 else []
            if intruders:
                event_id = None
                rel_path = generate_relative_snapshot_path(self.config.site_id, "placeholder")
                # Temp event_id to generate final path
                active_model_id = Path(self.config.model_path).stem if self.config.model_path else ""
                active_model_version = getattr(self.detector, "model_version", "") or ""
                temp_req = create_intrusion_event_request(
                    site_id=self.config.site_id,
                    camera_id=self.camera_id,
                    zone_id=self.zone_id,
                    intruders=intruders,
                    snapshot_rel_path="",
                    occurred_at_ms=timestamp_ms,
                    model_id=active_model_id,
                    model_version=active_model_version
                )
                event_id = temp_req.event_id
                rel_path = generate_relative_snapshot_path(self.config.site_id, event_id)

                # Persist evidence snapshot
                save_evidence_snapshot(
                    image_bgr=frame,
                    base_dir=self.config.snapshot_base_dir,
                    rel_path=rel_path,
                    detections=intruders,
                    polygon=self._pixel_zone(fw, fh)
                )

                req = create_intrusion_event_request(
                    site_id=self.config.site_id,
                    camera_id=self.camera_id,
                    zone_id=self.zone_id,
                    intruders=intruders,
                    snapshot_rel_path=rel_path,
                    occurred_at_ms=timestamp_ms,
                    event_id=event_id,
                    advisory=self.config.shadow_mode,
                    model_id=active_model_id,
                    model_version=active_model_version
                )

                lead_id, lead_score = self._lead_for(intruders)
                if lead_id:
                    req.employee_id = lead_id
                    req.identity_score = lead_score
                if self.grpc_client:
                    try:
                        self.grpc_client.submit_event_reliable(req)
                        logger.info("Submitted intrusion alert [%s] for zone %s", event_id, self.zone_id)
                    except Exception as e:
                        logger.error("Failed to transmit intrusion event: %s", e)

                if event_id:
                    clip_rel = os.path.splitext(rel_path)[0] + ".mp4"
                    self.clips.start(clip_rel, now_mono)
                    self._register_violation_segment(intruders, clip_rel)
                generated_events.append(event_id)
            if self.clips.recording:
                self.clips.tick(now_mono, self.intrusion_evaluator.occupied(now_mono) or now_mono < self._incident_open_until or now_mono < self._ppe_clip_until)

        # 2a. Pretrained helmet and vest model (only when its files are installed and the site switched the rule on)
        if (self.extra_models is not None and self.extra_models.ppe is not None and self.safety_reporter is not None
                and self.safety_source is not None and self.safety_source.is_on("ppe_zone")
                and self.sampler.should_sample("ppe_model", now_mono)):
            try:
                kind = self._ppe_signal.update(now_mono, self.extra_models.ppe.workers(frame))
            except Exception as e:  # a model error must never stop the camera
                logger.error("PPE model failed on a frame: %s", e)
                kind = None
            if kind:
                self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": "ppe_zone",
                                                     "occurred_at_ms": int(time.time() * 1000)})

        # 2b. Factory violation detector (head cover, face mask, smoking, fire and smoke, helmet and vest).
        # Sampled slowly and only when the site switched a rule on that this model is trained for.
        if (self.extra_models is not None and self.extra_models.factory is not None and self.safety_reporter is not None
                and self.safety_source is not None):
            can_run = runnable(self.extra_models.factory, self.safety_source.enabled)
            if self.extra_models.ppe is not None:
                can_run.discard("ppe_zone")   # the dedicated helmet and vest model already covers it
            if can_run and self.sampler.should_sample("factory_model", now_mono):
                try:
                    raised = self._factory_vote.update(now_mono, active_kinds(self.extra_models.factory.detect(frame), can_run))
                except Exception as e:  # a model error must never stop the camera
                    logger.error("Factory model failed on a frame: %s", e)
                    raised = []
                for kind in raised:
                    self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": kind,
                                                         "occurred_at_ms": int(time.time() * 1000)})

        # 2. PPE Compliance Rule (FR-AI-002 @ 0.5 FPS)
        if getattr(self.detector, "supports_ppe", False) and self.sampler.should_sample("ppe", now_mono):
            if cached_detections is None:
                cached_detections = self._detect(frame)

            violations = self.ppe_compliance.evaluate(cached_detections, now_mono)
            for v in violations:
                active_model_id = Path(self.config.model_path).stem if self.config.model_path else ""
                active_model_version = getattr(self.detector, "model_version", "") or ""
                temp_req = create_ppe_violation_event_request(
                    site_id=self.config.site_id,
                    camera_id=self.camera_id,
                    zone_id=self.zone_id,
                    violation=v,
                    snapshot_rel_path="",
                    occurred_at_ms=timestamp_ms,
                    model_id=active_model_id,
                    model_version=active_model_version
                )
                event_id = temp_req.event_id
                rel_path = generate_relative_snapshot_path(self.config.site_id, event_id)

                # Persist evidence snapshot
                all_dets = [v.person] + v.associated_equipment
                save_evidence_snapshot(
                    image_bgr=frame,
                    base_dir=self.config.snapshot_base_dir,
                    rel_path=rel_path,
                    detections=all_dets
                )

                req = create_ppe_violation_event_request(
                    site_id=self.config.site_id,
                    camera_id=self.camera_id,
                    zone_id=self.zone_id,
                    violation=v,
                    snapshot_rel_path=rel_path,
                    occurred_at_ms=timestamp_ms,
                    event_id=event_id,
                    advisory=self.config.shadow_mode,
                    model_id=active_model_id,
                    model_version=active_model_version
                )

                lead_id, lead_score = self._lead_for([v.person])
                if lead_id:
                    req.employee_id = lead_id
                    req.identity_score = lead_score
                if self.grpc_client:
                    try:
                        self.grpc_client.submit_event_reliable(req)
                        logger.info("Submitted PPE alert [%s] type=%s", event_id, v.violation_type)
                    except Exception as e:
                        logger.error("Failed to transmit PPE event: %s", e)

                # A short video clip next to the snapshot (same path, .mp4), like intrusion evidence.
                # One recorder: when a clip is already running this violation is covered by it.
                if event_id and not self.clips.recording:
                    self.clips.start(os.path.splitext(rel_path)[0] + ".mp4", now_mono)
                    self._ppe_clip_until = now_mono + 10.0

                generated_events.append(event_id)

        # Helmet and vest clips end on their own (the intrusion tick only runs while intrusion is sampled).
        if self.clips.recording and now_mono >= self._ppe_clip_until and not self.intrusion_evaluator.occupied(now_mono) and now_mono >= self._incident_open_until:
            self.clips.tick(now_mono, False)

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
        if self.heat_reporter is not None:
            batch = self.heatmap.take(time.monotonic(), force=True)
            if batch:
                self.heat_reporter.submit_payload({"camera_id": self.camera_id, **batch})
        if self.gate_reporter is not None:
            gb = self.gate.take(time.monotonic(), force=True)
            if gb:
                self.gate_reporter.submit_payload({"camera_id": self.camera_id, **gb})
        self.clips.finish()
        self.clips.wait(15)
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
        self.zone_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id)
        self.heat_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/heatmap")
        self.gate_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/gate-crossings")
        self.safety_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/safety-signals")
        self.safety_source = SafetyRulesSource(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id)
        self.extra_models = load_extra_models()
        self.capability_reporter = ZoneActivityReporter(os.getenv("EDGED_HTTP_ADDR", ""), config.shared_secret_token, lambda: config.site_id, path="/api/v1/edge/safety-capabilities", max_queue=2)
        # Production counting (design doc s.4): one poster per worker, built
        # exactly like the other edge reporters (disabled-safe: with no
        # EDGED_HTTP_ADDR/token it simply never enables, and the windows
        # object then closes windows locally, figures to the log). The whole
        # feature is off unless PRODUCTION_LINES_JSON configures count lines.
        self.production_poster = poster_from_config(config)
        self.production_windows = ProductionWindows(
            self.production_poster,
            parse_production_lines(config.production_lines_json),
            window_sec=parse_window_sec(config.production_window_sec),
        )
        # Governed self-learning (design doc s.6): one review producer per
        # worker, shared by every camera pipeline (dedupe is keyed by
        # camera). Off unless LEARNING_REVIEW_ENABLED is set; its poster
        # spools durably and delivers to edged's learning ingestion
        # endpoint (see worker.learning.review_poster).
        self.learning_producer = learning_producer_from_config(
            config, labels=list(getattr(detector, "labels", None) or [])
        )
        self.pipelines: Dict[str, CameraPipeline] = {}
        self.track_hold_sec = 1.5  # replaced by the Settings value once edged pushes it
        self._running = False
        self._heartbeat_thread: Optional[threading.Thread] = None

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
            keep_clear_source=KeepClearSource(os.getenv("EDGED_HTTP_ADDR", ""), self.config.shared_secret_token, lambda: self.config.site_id, camera_id),
            gate_source=GateLineSource(os.getenv("EDGED_HTTP_ADDR", ""), self.config.shared_secret_token, lambda: self.config.site_id, camera_id)
        )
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
        for pipe in list(self.pipelines.values()):
            pipe.start()

        if self.grpc_client:
            self._heartbeat_thread = threading.Thread(target=self._heartbeat_loop, daemon=True, name="heartbeat-supervisor")
            self._heartbeat_thread.start()

        logger.info("AIWorkerSupervisor started with %d camera pipelines.", len(self.pipelines))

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
        if self._heartbeat_thread and self._heartbeat_thread.is_alive():
            self._heartbeat_thread.join(timeout=2)
        if self.grpc_client:
            self.grpc_client.close()
        logger.info("AIWorkerSupervisor shutdown complete.")
