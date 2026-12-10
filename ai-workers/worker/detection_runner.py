import logging
import time
from datetime import datetime, timezone
from typing import Callable, List, Optional, Tuple

import numpy as np

from worker.counting.production import CameraProductionCounter
from worker.extra_models import VEHICLE_LABELS
from worker.inference import Detection, ONNXDetector
from worker.iou_tracker import IoUTracker
from worker.learning.drift import DriftMonitor
from worker.learning.review_producer import LearningReviewProducer

logger = logging.getLogger(__name__)


class DetectionRunner:
    """
    Runs the detector for one camera: splits people from vehicles, gives
    each person a track id, and feeds the same detector output to the
    production counter, the learning review producer and the drift watch.

    Extracted from CameraPipeline (pipeline decomposition); the people
    tracker is fed exactly as before and the item counter keeps its own
    separate tracker, untouched by this one.
    """

    def __init__(
        self,
        camera_id: str,
        detector: ONNXDetector,
        sample_fps: float,
        production_counter: Optional[CameraProductionCounter] = None,
        learning_producer: Optional[LearningReviewProducer] = None,
        drift_monitor: Optional[DriftMonitor] = None,
        review_snapshot_saver: Optional[Callable] = None,
    ):
        self.camera_id = camera_id
        self.detector = detector
        # A track survives about 1.5 s without a detection, whatever the sample rate.
        self.tracker = IoUTracker(max_missed=max(3, round(1.5 * sample_fps)))
        self.production_counter = production_counter
        self.learning_producer = learning_producer
        self.drift_monitor = drift_monitor
        self._review_snapshot_saver = review_snapshot_saver
        self.vehicles: List[Detection] = []

    def detect(self, frame: np.ndarray) -> Tuple[List[Detection], List[Detection], List[Detection]]:
        """Returns (all detections, people with track ids, vehicles)."""
        detections = self.detector.detect(frame)
        people = [d for d in detections if "person" in d.label.lower()]
        self.vehicles = [d for d in detections if d.label.lower() in VEHICLE_LABELS]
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
                lambda item_id, det: self._review_snapshot_saver(item_id, det, frame),
            )
        if self.drift_monitor is not None:
            # Feed the drift watch from the same finalized detections:
            # it tracks this camera's confidence distribution and flags
            # a shift — with the site — before it poisons the feedback
            # pool. The camera name is not known at this layer (the
            # review producer makes the same choice); the flag's join
            # key is the camera id. The monitor never raises by
            # contract, and the guard keeps even a broken monitor from
            # touching the frame path.
            try:
                self.drift_monitor.observe(
                    self.camera_id, "", [d.confidence for d in detections],
                )
            except Exception as exc:
                logger.warning(
                    "drift observation for camera %s failed: %s", self.camera_id, exc,
                )
        return detections, people, self.vehicles

    def set_track_hold(self, seconds: float, sample_fps: float) -> None:
        """How long a person can vanish (occlusion, missed detection) and keep the same id."""
        self.tracker.max_missed = max(1, round(float(seconds) * sample_fps))
