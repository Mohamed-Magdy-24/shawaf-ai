"""Drift-monitor wiring: the detection-runner feed, the pipeline
pass-through and the supervisor's enable gate.

The drift producer itself (tracker statistics, poster custody, the
monitor's cooldown) is covered by test_drift.py. These tests cover
only the wiring the learning-loop staging left undone:

- enabled: DetectionRunner hands every detection batch's confidences
  to the shared DriftMonitor, and a real monitor flags a shifted
  camera through that feed;
- disabled (the default): no monitor is built, pipelines hold None,
  and the detection path returns exactly what it returned before;
- failure isolation: a monitor whose observe() raises cannot break
  the frame path.
"""

import os
from unittest import mock

import numpy as np
import pytest

from worker.config import WorkerConfig
from worker.detection_runner import DetectionRunner
from worker.inference import Detection
from worker.learning.drift import CameraDriftTracker, DriftMonitor
from worker.pipeline import AIWorkerSupervisor, CameraPipeline

SITE = "11111111-1111-4111-8111-111111111111"
FRAME = np.zeros((360, 640, 3), dtype=np.uint8)
FULL_ZONE = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)]
RTSP = "rtsp://127.0.0.1:58556/token/live"


def det(label, confidence):
    return Detection(10, 10, 60, 90, label, confidence, 0)


class FakeDetector:
    def __init__(self, dets):
        self.dets = dets
        self.labels = ["person", "car", "carton"]

    def is_loaded(self):
        return True

    def detect(self, frame):
        return list(self.dets)


class RecordingMonitor:
    """A drift monitor double: records every observe() call."""

    def __init__(self):
        self.calls = []

    def observe(self, camera_id, camera_name, confidences):
        self.calls.append((camera_id, camera_name, list(confidences)))
        return None


class ExplodingMonitor:
    """A drift monitor double whose observe() always raises."""

    def observe(self, *args, **kwargs):
        raise RuntimeError("drift monitor exploded")


class RecordingPoster:
    def __init__(self):
        self.flags = []

    def submit(self, flag):
        self.flags.append(flag)
        return True


def make_config(tmp, **overrides):
    with mock.patch.dict(os.environ, {}, clear=True):
        config = WorkerConfig(site_id=SITE)
    config.snapshot_base_dir = tmp
    config.learning_spool_dir = os.path.join(tmp, "learning-spool")
    for key, value in overrides.items():
        setattr(config, key, value)
    return config


# ----------------------------------------------------------------------
# The runner feed (enabled)
# ----------------------------------------------------------------------
def test_runner_feeds_the_frames_confidences_to_the_monitor():
    monitor = RecordingMonitor()
    dets = [det("person", 0.9), det("car", 0.42), det("carton", 0.77)]
    runner = DetectionRunner("cam-1", FakeDetector(dets), 5.0, drift_monitor=monitor)

    detections, people, vehicles = runner.detect(FRAME)

    assert monitor.calls == [("cam-1", "", [0.9, 0.42, 0.77])]
    # The feed does not disturb the runner's own outputs.
    assert [d.label for d in detections] == ["person", "car", "carton"]
    assert [d.label for d in people] == ["person"]
    assert [d.label for d in vehicles] == ["car"]


def test_runner_feeds_an_empty_batch_without_incident():
    monitor = RecordingMonitor()
    runner = DetectionRunner("cam-1", FakeDetector([]), 5.0, drift_monitor=monitor)

    assert runner.detect(FRAME) == ([], [], [])
    assert monitor.calls == [("cam-1", "", [])]


def test_a_real_monitor_flags_a_shifted_camera_through_the_runner():
    poster = RecordingPoster()
    monitor = DriftMonitor(
        poster,
        lambda: SITE,
        tracker_factory=lambda: CameraDriftTracker(
            baseline_samples=10, window_samples=10, min_window=5,
        ),
    )
    runner = DetectionRunner(
        "cam-1",
        FakeDetector([det("carton", 0.9) for _ in range(5)]),
        5.0,
        drift_monitor=monitor,
    )
    runner.detect(FRAME)
    runner.detect(FRAME)  # 10 confident samples: the baseline is frozen
    assert poster.flags == []

    runner.detector = FakeDetector([det("carton", 0.4) for _ in range(5)])
    runner.detect(FRAME)  # one judged window of shifted confidences

    assert len(poster.flags) == 1
    flag = poster.flags[0]
    assert flag.site_id == SITE
    assert flag.camera_id == "cam-1"
    assert "mean confidence shifted" in flag.reason


# ----------------------------------------------------------------------
# Disabled: zero calls, unchanged behaviour
# ----------------------------------------------------------------------
def test_runner_without_a_monitor_returns_the_unwired_results():
    dets = [det("person", 0.9), det("car", 0.42)]
    plain = DetectionRunner("cam-1", FakeDetector(dets), 5.0)
    explicit = DetectionRunner("cam-1", FakeDetector(dets), 5.0, drift_monitor=None)
    assert plain.drift_monitor is None and explicit.drift_monitor is None

    for runner in (plain, explicit):
        detections, people, vehicles = runner.detect(FRAME)
        assert [d.label for d in detections] == ["person", "car"]
        assert [d.label for d in people] == ["person"]
        assert people[0].track_id >= 0  # the people tracker still ran
        assert [d.label for d in vehicles] == ["car"]


def test_supervisor_builds_no_monitor_unless_enabled(tmp_path):
    supervisor = AIWorkerSupervisor(
        make_config(str(tmp_path)), FakeDetector([]),
    )
    assert supervisor.drift_monitor is None

    pipe = supervisor.add_camera_pipeline("cam-1", RTSP, "zone-1", FULL_ZONE)
    assert pipe.drift_monitor is None
    assert pipe._runner.drift_monitor is None


def test_supervisor_shares_one_monitor_with_every_pipeline_when_enabled(tmp_path):
    supervisor = AIWorkerSupervisor(
        make_config(str(tmp_path), learning_drift_enabled=True),
        FakeDetector([]),
    )
    assert isinstance(supervisor.drift_monitor, DriftMonitor)

    pipe = supervisor.add_camera_pipeline("cam-1", RTSP, "zone-1", FULL_ZONE)
    assert pipe.drift_monitor is supervisor.drift_monitor
    assert pipe._runner.drift_monitor is supervisor.drift_monitor


def test_pipeline_passes_the_monitor_to_its_runner(tmp_path):
    monitor = RecordingMonitor()
    pipe = CameraPipeline(
        "cam-1", RTSP, "zone-1", FULL_ZONE,
        make_config(str(tmp_path)), FakeDetector([det("person", 0.9)]), None,
        drift_monitor=monitor,
    )
    assert pipe.drift_monitor is monitor
    assert pipe._runner.drift_monitor is monitor

    pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0)
    assert monitor.calls == [("cam-1", "", [0.9])]


# ----------------------------------------------------------------------
# Failure isolation
# ----------------------------------------------------------------------
def test_an_exploding_monitor_cannot_break_the_frame_path():
    dets = [det("person", 0.9), det("car", 0.42), det("carton", 0.77)]
    runner = DetectionRunner(
        "cam-1", FakeDetector(dets), 5.0, drift_monitor=ExplodingMonitor(),
    )
    for _ in range(3):
        detections, people, vehicles = runner.detect(FRAME)
        assert [d.label for d in detections] == ["person", "car", "carton"]
        assert [d.label for d in people] == ["person"]
        assert [d.label for d in vehicles] == ["car"]
