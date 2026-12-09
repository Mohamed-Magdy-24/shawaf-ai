"""Pipeline wiring: the attributor is consulted per violation, only then.

Uses the established FakeDetector pattern (tests/test_tracker_overlay.py):
a synthetic person standing in a full-frame zone raises one intrusion
event, and the recording attributor must see exactly that event — and
nothing at all on frames that raise no event.
"""
import numpy as np

from worker.config import WorkerConfig
from worker.inference import Detection
from worker.pipeline import CameraPipeline


class FakeDetector:
    def __init__(self, dets):
        self.dets = dets

    def is_loaded(self):
        return True

    def detect(self, frame):
        return self.dets


class RecordingAttributor:
    def __init__(self):
        self.calls = []

    def attribute_event(self, event_id, camera_id, image_bgr, detections, wall_now):
        self.calls.append((event_id, camera_id, list(detections)))
        return None


def _pipeline(tmp_path, attributor):
    cfg = WorkerConfig()
    cfg.site_id = "site-1"
    cfg.snapshot_base_dir = str(tmp_path)
    cfg.cooldown_sec = 0.0
    person = Detection(100, 50, 300, 200, "person", 0.9, 0)
    return CameraPipeline(
        "cam-1", "rtsp://127.0.0.1:58556/token/live", "zone-1",
        [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)],
        cfg, FakeDetector([person]), None,
        person_attributor=attributor,
    )


def test_violation_consults_the_attributor_once_with_the_event(tmp_path):
    attributor = RecordingAttributor()
    pipe = _pipeline(tmp_path, attributor)
    frame = np.zeros((360, 640, 3), dtype=np.uint8)
    events = pipe.process_frame(frame, timestamp_ms=1731945000000, now_mono=1.0)
    assert len(events) == 1
    assert len(attributor.calls) == 1
    event_id, camera_id, detections = attributor.calls[0]
    assert event_id == events[0] and camera_id == "cam-1"
    assert len(detections) == 1  # the intruder, not bystanders


def test_no_violation_no_attribution(tmp_path):
    attributor = RecordingAttributor()
    pipe = _pipeline(tmp_path, attributor)
    pipe.set_zone([])  # no zone: no intrusion alerts at all
    frame = np.zeros((360, 640, 3), dtype=np.uint8)
    assert pipe.process_frame(frame, timestamp_ms=1731945000000, now_mono=1.0) == []
    assert attributor.calls == []


def test_pipeline_without_an_attributor_behaves_as_before(tmp_path):
    pipe = _pipeline(tmp_path, None)
    frame = np.zeros((360, 640, 3), dtype=np.uint8)
    events = pipe.process_frame(frame, timestamp_ms=1731945000000, now_mono=1.0)
    assert len(events) == 1  # the violation path is untouched
