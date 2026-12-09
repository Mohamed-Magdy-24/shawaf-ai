"""Pipeline wiring: zones v2 replaces the legacy check only when live.

Uses the established FakeDetector pattern (tests/test_tracker_overlay.py,
worker/persons/tests/test_pipeline_integration.py). The floor world is
the zones_sync fixtures': a person standing at floor (5.35, 0.9) is
deep inside the restricted zone; at (1.0, 0.9) they are outside every
zone and door.
"""
import numpy as np

from worker.config import WorkerConfig
from worker.floor_zones import FloorZoneEvaluator
from worker.inference import Detection
from worker.pipeline import CameraPipeline
from worker.zones_sync.client import FloorPlanStore
from worker.zones_sync.plan import build_plan
from worker.zones_sync.tests.floor_fixtures import documents, person_at

FRAME = np.zeros((360, 640, 3), dtype=np.uint8)
INSIDE = person_at(5.35, 0.9)    # deep inside the restricted floor zone
OUTSIDE = person_at(1.0, 0.9)    # outside every floor zone


class FakeDetector:
    def __init__(self, dets):
        self.dets = dets

    def is_loaded(self):
        return True

    def detect(self, frame):
        return self.dets


def _config(tmp_path):
    cfg = WorkerConfig()
    cfg.site_id = "site-1"
    cfg.snapshot_base_dir = str(tmp_path)
    cfg.cooldown_sec = 0.0
    return cfg


def _pipeline(tmp_path, detector, polygon, floor_zones=None):
    return CameraPipeline(
        "cam-1", "rtsp://127.0.0.1:58556/token/live", "zone-1", polygon,
        _config(tmp_path), detector, None, floor_zones=floor_zones,
    )


def _live_evaluator():
    store = FloorPlanStore()
    store.swap(build_plan(documents()))
    return FloorZoneEvaluator("cam-1", store)


def test_flag_off_legacy_behaviour_is_unchanged(tmp_path):
    # No evaluator wired: a person in the full-frame legacy zone alerts
    # exactly as before the adoption.
    pipe = _pipeline(tmp_path, FakeDetector([INSIDE]),
                     [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)])
    events = pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0)
    assert len(events) == 1


def test_inactive_evaluator_falls_back_to_legacy(tmp_path):
    # Evaluator wired but the store is empty (sync has not landed, or
    # the backend refused): the legacy polygon remains in charge.
    pipe = _pipeline(tmp_path, FakeDetector([INSIDE]),
                     [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)],
                     floor_zones=FloorZoneEvaluator("cam-1", FloorPlanStore()))
    events = pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0)
    assert len(events) == 1
    # And with no legacy zone either, still no alerts — as before.
    pipe = _pipeline(tmp_path, FakeDetector([INSIDE]), [],
                     floor_zones=FloorZoneEvaluator("cam-1", FloorPlanStore()))
    assert pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0) == []


def test_live_floor_path_replaces_the_legacy_check(tmp_path):
    # No legacy polygon at all: the legacy path could never alert here.
    # The floor path alerts once the entry is confirmed (0.3 m deep for
    # 2 s), once per episode.
    pipe = _pipeline(tmp_path, FakeDetector([INSIDE]), [], floor_zones=_live_evaluator())
    assert pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0) == []
    events = pipe.process_frame(FRAME, timestamp_ms=1731945002500, now_mono=3.5)
    assert len(events) == 1
    # Still standing inside on the next sampled frame: no second alert.
    assert pipe.process_frame(FRAME, timestamp_ms=1731945003000, now_mono=4.0) == []


def test_live_floor_path_ignores_people_outside_the_zone(tmp_path):
    pipe = _pipeline(tmp_path, FakeDetector([OUTSIDE]), [], floor_zones=_live_evaluator())
    assert pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0) == []
    assert pipe.process_frame(FRAME, timestamp_ms=1731945002500, now_mono=3.5) == []


def test_config_flag_defaults_off(tmp_path):
    cfg = _config(tmp_path)
    assert cfg.zones_v2_enabled is False
    assert cfg.zones_sync_poll_sec == 60.0
