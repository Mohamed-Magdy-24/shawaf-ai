from worker.inference import Detection
from worker.iou_tracker import IoUTracker
from worker.pipeline import CameraPipeline
from worker.config import WorkerConfig
import numpy as np


def det(x1, y1, x2, y2, label="person"):
    return Detection(x1, y1, x2, y2, label, 0.9, 0)


def test_same_person_keeps_id_and_new_person_gets_new_id():
    t = IoUTracker()
    a = t.update([det(10, 10, 50, 100)])
    assert a[0].track_id == 1
    b = t.update([det(12, 11, 52, 101), det(200, 10, 250, 100)])
    assert b[0].track_id == 1 and b[1].track_id == 2


def test_id_is_not_reused_after_person_leaves():
    t = IoUTracker(max_missed=1)
    t.update([det(10, 10, 50, 100)])
    t.update([]); t.update([])
    c = t.update([det(10, 10, 50, 100)])
    assert c[0].track_id == 2


class FakeDetector:
    def __init__(self, dets): self.dets = dets
    def is_loaded(self): return True
    def detect(self, frame): return self.dets


def make(dets):
    cfg = WorkerConfig()
    cfg.site_id = "s"
    return CameraPipeline("cam", "rtsp://127.0.0.1:58556/token/live", "zone-1", [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)], cfg, FakeDetector(dets), None)


def test_overlay_is_none_before_any_inference():
    assert make([]).get_overlay() is None


def test_overlay_normalised_people_only_and_polygon_clamped():
    p = make([det(70, 57, 352, 288), det(0, 0, 10, 10, "chair")])
    p._detect(np.zeros((576, 704, 3), dtype=np.uint8))
    o = p.get_overlay()
    assert o["frame_width"] == 704 and o["frame_height"] == 576
    assert len(o["detections"]) == 1 and o["detections"][0]["track_id"] == 1
    assert abs(o["detections"][0]["x1"] - 0.0994) < 0.001
    assert o["detections"][0]["in_zone"] is True
    assert all(0 <= v <= 1 for pt in o["polygon"] for v in pt)


def test_no_zone_marks_nobody_in_zone_and_publishes_empty_polygon():
    p = make([det(70, 57, 352, 288)])
    p.set_zone([])
    p._detect(np.zeros((576, 704, 3), dtype=np.uint8))
    o = p.get_overlay()
    assert o["polygon"] == [] and o["detections"][0]["in_zone"] is False


def test_empty_detections_give_empty_but_fresh_overlay():
    p = make([])
    p._detect(np.zeros((576, 704, 3), dtype=np.uint8))
    o = p.get_overlay()
    assert o["detections"] == [] and o["age_ms"] < 1000
