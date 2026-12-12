import logging
import time
import uuid
from typing import List, Optional

from worker.extra_models import ExtraModels, PpeSignalMonitor, VEHICLE_LABELS
from worker.factory_rules import SignalVote, active_kinds, runnable
from worker.inference import Detection
from worker.safety_rules import FallDetector, FightMonitor, KeepClearMonitor, NearMissMonitor
from worker.safety_runtime import KeepClearSource, SafetyRulesSource
from worker.sampler import MultiRateFrameSampler
from worker.zone_timers import ZoneActivityReporter

logger = logging.getLogger(__name__)


class SafetyMonitors:
    """
    The site-switched safety rules for one camera: fall, fight, near-miss
    and blocked-exit monitors (fed from the detection overlay), the
    pretrained PPE model vote, the factory violation model vote, and the
    periodic capability report.

    Extracted from CameraPipeline (pipeline decomposition); every gate,
    cadence and payload is unchanged from the in-pipeline original.
    """

    def __init__(
        self,
        camera_id: str,
        extra_models: Optional[ExtraModels],
        safety_source: Optional[SafetyRulesSource],
        safety_reporter: Optional[ZoneActivityReporter],
        capability_reporter: Optional[ZoneActivityReporter],
        keep_clear_source: Optional[KeepClearSource],
        sampler: MultiRateFrameSampler,
        detector,
        suppressed_kinds=None,
    ):
        self.camera_id = camera_id
        self.extra_models = extra_models
        self.safety_source = safety_source
        self.safety_reporter = safety_reporter
        self.capability_reporter = capability_reporter
        self.keep_clear_source = keep_clear_source
        self.sampler = sampler
        self.detector = detector
        self.fall = FallDetector()
        self.fight = FightMonitor()
        self.near_miss = NearMissMonitor()
        self._ppe_signal = PpeSignalMonitor()
        self._factory_vote = SignalVote()
        # Role-rule enforce (ROLE_BASED_RULES slice 3): a callable
        # returning the factory kinds the role engine now owns
        # per-person (head_cover / face_mask), so the camera-level
        # signal does not double-report what enforce judges by
        # person + place. None / empty = legacy behaviour.
        self._suppressed_kinds = suppressed_kinds
        self._next_capability = 0.0
        self._keep_clear_area = None
        self._keep_clear = None

    def report_from_overlay(self, now: float, people: List[Detection], vehicles: List[Detection], w: int, h: int) -> None:
        """Runs the box-driven safety monitors for one detection frame and
        submits any raised signals. Called from the overlay publish, which
        is where normalised people/vehicle boxes are at hand."""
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
                vb = [(d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in vehicles]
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

    def run_ppe_model(self, frame, now_mono: float) -> None:
        """Pretrained helmet and vest model (only when its files are installed and the site switched the rule on)."""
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

    def run_factory_model(self, frame, now_mono: float):
        """Factory violation detector (head cover, face mask, smoking, fire and smoke, helmet and vest).
        Sampled slowly and only when the site switched a rule on that this model is trained for.

        Returns the frame's factory detections when sampled (else
        None) so the pipeline can attach missing-PPE boxes to
        tracked people for role-rule evaluation; the camera-level
        vote/signal behaviour is unchanged, except kinds the role
        engine owns in enforce mode are not double-reported.
        """
        if (self.extra_models is not None and self.extra_models.factory is not None and self.safety_reporter is not None
                and self.safety_source is not None):
            can_run = runnable(self.extra_models.factory, self.safety_source.enabled)
            if self.extra_models.ppe is not None:
                can_run.discard("ppe_zone")   # the dedicated helmet and vest model already covers it
            if can_run and self.sampler.should_sample("factory_model", now_mono):
                try:
                    dets = self.extra_models.factory.detect(frame)
                    raised = self._factory_vote.update(now_mono, active_kinds(dets, can_run))
                except Exception as e:  # a model error must never stop the camera
                    logger.error("Factory model failed on a frame: %s", e)
                    return None
                suppressed = set()
                if self._suppressed_kinds is not None:
                    try:
                        suppressed = set(self._suppressed_kinds() or ())
                    except Exception as e:
                        logger.error("Suppressed-kinds check failed: %s", e)
                for kind in raised:
                    if kind in suppressed:
                        continue
                    self.safety_reporter.submit_payload({"id": str(uuid.uuid4()), "camera_id": self.camera_id, "kind": kind,
                                                         "occurred_at_ms": int(time.time() * 1000)})
                return dets
        return None
