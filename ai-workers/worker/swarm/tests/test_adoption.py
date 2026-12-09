"""Live adoption of the swarm coordinator: config, bridge, pipeline wiring.

The coordinator's own merge rules are covered by test_coordinator.py;
these tests cover the adoption layer (worker/swarm/adoption.py) and the
seams it hangs off:

- the four SWARM_* WorkerConfig fields, in the codebase's env-backed
  style, defaulting off;
- the bridge factory's fail-off behaviour (disabled, topology-less);
- coordinator failure isolation: a coordinator that raises on every
  call must not leak one exception into the pipeline;
- the two-camera guarantee through the live path: two real
  CameraPipelines sharing one bridge see the same person — one
  identity, one violation episode;
- the production export: two cameras watching the same sealing point
  report one carton to the window snapshot, not two, and a poster
  refusal keeps the figure for the widened window;
- replay idempotency: a bridge rebuilt over a populated folder store
  restores the counts, and re-observing the same track changes nothing.
"""
import os
import tempfile
import unittest
from datetime import datetime, timezone
from types import SimpleNamespace
from unittest import mock

import numpy as np

from worker.config import WorkerConfig
from worker.counting.production import (
    ProductionLineSpec,
    ProductionWindows,
    parse_production_lines,
)
from worker.inference import Detection
from worker.pipeline import CameraPipeline
from worker.swarm.adoption import SwarmBridge, bridge_from_config, sealed_points_from_lines
from worker.swarm.config import SwarmConfig, coordinator_from_config
from worker.swarm.coordinator import Coordinator
from worker.swarm.store import FolderEventStore, InMemoryEventStore
from worker.swarm.topology import CameraTopology

T0 = 1731945000.0
WALL0 = datetime(2026, 12, 7, 8, 0, tzinfo=timezone.utc)
WALL1 = datetime(2026, 12, 7, 9, 0, tzinfo=timezone.utc)
WALL2 = datetime(2026, 12, 7, 10, 0, tzinfo=timezone.utc)

OVERLAP_TOPOLOGY = '{"overlaps": [["cam-a", "cam-b"]]}'
FULL_ZONE = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)]


class FixedEmbedder:
    """One appearance for everybody: every person crop embeds identically."""

    def embed(self, crop_bgr):
        return np.array([1.0, 0.0, 0.0])


class Clock:
    def __init__(self, now=T0):
        self.now = now

    def __call__(self):
        return self.now


def swarm_config(**overrides):
    config = WorkerConfig(site_id="site-1")
    config.swarm_enabled = True
    config.swarm_topology_json = OVERLAP_TOPOLOGY
    for key, value in overrides.items():
        setattr(config, key, value)
    return config


def make_bridge(clock=None, embedder=None, store=None, sealed_points=()):
    coordinator = Coordinator(
        settings=SwarmConfig(),
        topology=CameraTopology(overlaps={("cam-a", "cam-b")}),
        store=store or InMemoryEventStore(),
    )
    return SwarmBridge(
        coordinator,
        site_id="site-1",
        agent_id="worker-1",
        embedder=embedder if embedder is not None else FixedEmbedder(),
        clock=clock or Clock(),
        sealed_points=sealed_points,
    )


def person(track_id=1):
    return Detection(100, 50, 300, 200, "person", 0.9, 0, track_id=track_id)


FRAME = np.zeros((360, 640, 3), dtype=np.uint8)


# ----------------------------------------------------------------------
# Config surface
# ----------------------------------------------------------------------
class SwarmConfigFieldTests(unittest.TestCase):
    def test_swarm_fields_default_off(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            config = WorkerConfig()
        self.assertFalse(config.swarm_enabled)
        self.assertEqual(config.swarm_topology_json, "")
        self.assertEqual(config.swarm_config_json, "")
        self.assertEqual(config.swarm_store_dir, "")

    def test_swarm_fields_read_the_environment(self):
        env = {
            "SWARM_ENABLED": "true",
            "SWARM_TOPOLOGY_JSON": OVERLAP_TOPOLOGY,
            "SWARM_CONFIG_JSON": '{"person_window_sec": 4}',
            "SWARM_STORE_DIR": "/tmp/swarm-store",
        }
        with mock.patch.dict(os.environ, env, clear=True):
            config = WorkerConfig()
        self.assertTrue(config.swarm_enabled)
        self.assertEqual(config.swarm_topology_json, OVERLAP_TOPOLOGY)
        self.assertEqual(config.swarm_config_json, '{"person_window_sec": 4}')
        self.assertEqual(config.swarm_store_dir, "/tmp/swarm-store")

    def test_bridge_factory_is_inert_by_default(self):
        self.assertIsNone(bridge_from_config(WorkerConfig(site_id="site-1")))

    def test_bridge_factory_refuses_a_topologyless_swarm(self):
        config = swarm_config(swarm_topology_json="")
        self.assertIsNone(bridge_from_config(config))

    def test_bridge_factory_builds_when_configured(self):
        bridge = bridge_from_config(swarm_config(), embedder=FixedEmbedder())
        self.assertIsNotNone(bridge)
        self.assertEqual(bridge.heartbeat_interval_sec, 5.0)


# ----------------------------------------------------------------------
# Failure isolation
# ----------------------------------------------------------------------
class ExplodingCoordinator:
    """Every coordinator entry point raises: the bridge must absorb it."""

    def ingest(self, event):
        raise RuntimeError("coordinator down")

    def counts(self):
        raise RuntimeError("coordinator down")

    def record_heartbeat(self, *args):
        raise RuntimeError("coordinator down")

    def reassignment_plan(self, now):
        raise RuntimeError("coordinator down")


class FailureIsolationTests(unittest.TestCase):
    def test_bridge_methods_never_raise(self):
        bridge = SwarmBridge(
            ExplodingCoordinator(), site_id="site-1", agent_id="worker-1",
            embedder=FixedEmbedder(), clock=Clock(), sealed_points=("P3",),
        )
        bridge.observe_camera("cam-a", FRAME, [person()], [])
        bridge.note_violation("cam-a", "evt-1", 1, "zone-1")
        spec = ProductionLineSpec(
            role="cartons_sealed", line=((0.0, 0.5), (1.0, 0.5)),
            classes=("carton",), point_id="P3",
        )
        crossing = SimpleNamespace(track_id=7, direction="forward")
        bridge.note_crossing("cam-a", spec, crossing)
        self.assertIsNone(bridge.cartons_for_window())
        bridge.commit_window()  # must not raise either
        bridge.tick(T0, ("cam-a",))
        self.assertIsNone(bridge.counts())


# ----------------------------------------------------------------------
# Bridge behaviour: generations, crossing filters, window protocol
# ----------------------------------------------------------------------
class BridgeFeedTests(unittest.TestCase):
    def test_recycled_track_id_starts_a_new_generation(self):
        clock = Clock()
        store = InMemoryEventStore()
        bridge = make_bridge(clock=clock, store=store)
        bridge.observe_camera("cam-a", FRAME, [person(track_id=5)], [])
        self.assertEqual(bridge.counts().persons, 1)
        # The track vanishes (empty frame) and the id is recycled much
        # later for somebody else: a new sighting, a second identity.
        bridge.observe_camera("cam-a", FRAME, [], [])
        clock.now = T0 + 3600.0

        class OtherEmbedder:
            def embed(self, crop_bgr):
                return np.array([0.0, 1.0, 0.0])

        bridge._embedder = OtherEmbedder()
        bridge.observe_camera("cam-a", FRAME, [person(track_id=5)], [])
        self.assertEqual(bridge.counts().persons, 2)
        sightings = [e for e in store.events() if e.kind == "sighting"]
        self.assertEqual(len(sightings), 2)
        self.assertNotEqual(sightings[0].event_id, sightings[1].event_id)
        self.assertNotEqual(sightings[0].local_track_id, sightings[1].local_track_id)

    def test_crossing_filters(self):
        store = InMemoryEventStore()
        bridge = make_bridge(store=store)
        forward = SimpleNamespace(track_id=7, direction="forward")
        reverse = SimpleNamespace(track_id=7, direction="reverse")
        sealing = ProductionLineSpec(
            role="cartons_sealed", line=((0.0, 0.5), (1.0, 0.5)),
            classes=("carton",), point_id="P3",
        )
        unnamed = ProductionLineSpec(
            role="cartons_sealed", line=((0.0, 0.5), (1.0, 0.5)), classes=("carton",),
        )
        bags = ProductionLineSpec(
            role="bags", line=((0.0, 0.5), (1.0, 0.5)), classes=("bag",), point_id="P2",
        )
        bridge.note_crossing("cam-a", bags, forward)       # not the sealing role
        bridge.note_crossing("cam-a", unnamed, forward)    # no point named
        bridge.note_crossing("cam-a", sealing, reverse)    # not a forward crossing
        self.assertEqual(store.events(), [])
        bridge.note_crossing("cam-a", sealing, forward)
        self.assertEqual(len(store.events()), 1)
        event = store.events()[0]
        self.assertEqual(event.kind, "crossing")
        self.assertEqual(event.point_id, "P3")

    def test_sealed_points_come_from_the_sealing_lines(self):
        lines = parse_production_lines(
            '{"cam-a": [{"role": "cartons_sealed", "line": [0, 0.5, 1, 0.5], "point": "P3"},'
            ' {"role": "bags", "line": [0, 0.5, 1, 0.5], "point": "P2"}],'
            ' "cam-b": [{"role": "cartons_sealed", "line": [0, 0.5, 1, 0.5], "point": "P3"}]}'
        )
        self.assertEqual(sealed_points_from_lines(lines), ("P3",))


# ----------------------------------------------------------------------
# The two-camera guarantee through the live pipeline path
# ----------------------------------------------------------------------
class FakeDetector:
    def __init__(self, dets):
        self.dets = dets

    def is_loaded(self):
        return True

    def detect(self, frame):
        return self.dets


def make_pipeline(tmp_dir, camera_id, config, bridge):
    config.snapshot_base_dir = tmp_dir
    return CameraPipeline(
        camera_id, "rtsp://127.0.0.1:58556/token/live", "zone-1", FULL_ZONE,
        config, FakeDetector([person()]), None, swarm_feed=bridge,
    )


class TwoCameraPipelineTests(unittest.TestCase):
    def test_same_person_two_cameras_one_identity_one_episode(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = swarm_config()
            config.cooldown_sec = 0.0
            bridge = bridge_from_config(config, embedder=FixedEmbedder())
            self.assertIsNotNone(bridge)
            # The factory's clock is wall time; pin the bridge's clock so
            # both cameras' observations land inside the merge window.
            bridge._clock = Clock()

            pipe_a = make_pipeline(tmp, "cam-a", config, bridge)
            pipe_b = make_pipeline(tmp, "cam-b", config, bridge)
            events_a = pipe_a.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0)
            events_b = pipe_b.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0)
            self.assertEqual(len(events_a), 1)
            self.assertEqual(len(events_b), 1)

            counts = bridge.counts()
            self.assertEqual(counts.persons, 1)
            self.assertEqual(counts.violations_by_zone, {"zone-1": 1})

    def test_pipeline_without_a_bridge_is_unchanged(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = WorkerConfig(site_id="site-1")
            config.cooldown_sec = 0.0
            config.snapshot_base_dir = tmp
            pipe = CameraPipeline(
                "cam-a", "rtsp://127.0.0.1:58556/token/live", "zone-1", FULL_ZONE,
                config, FakeDetector([person()]), None,
            )
            events = pipe.process_frame(FRAME, timestamp_ms=1731945000000, now_mono=1.0)
            self.assertEqual(len(events), 1)


# ----------------------------------------------------------------------
# Production export: deduped cartons into the window snapshot
# ----------------------------------------------------------------------
class FakePoster:
    def __init__(self, enabled=True, accept=True):
        self.enabled = enabled
        self.accept = accept
        self.calls = []

    def submit(self, snapshot, window_start, window_end):
        self.calls.append((snapshot, window_start, window_end))
        return self.accept


def item(label, cx, y2, w=200.0, h=300.0):
    return SimpleNamespace(
        x1=cx - w / 2, y1=y2 - h, x2=cx + w / 2, y2=y2,
        label=label, confidence=0.9, class_id=0, track_id=-1,
    )


DOWN = (300.0, 370.0, 440.0, 560.0, 640.0)


def cross(counter, cx=500.0, t0=0.0):
    for i, y2 in enumerate(DOWN):
        counter.update(t0 + float(i) * 0.1, [item("carton", cx, y2)], 1000, 1000)


def sealing_lines():
    return parse_production_lines(
        '{"cam-a": [{"role": "cartons_sealed", "line": [0, 0.5, 1, 0.5], "point": "P3"}],'
        ' "cam-b": [{"role": "cartons_sealed", "line": [0, 0.5, 1, 0.5], "point": "P3"}]}'
    )


class CartonWindowExportTests(unittest.TestCase):
    def test_same_carton_two_cameras_counts_once_in_the_snapshot(self):
        bridge = make_bridge(sealed_points=("P3",))
        poster = FakePoster()
        windows = ProductionWindows(
            poster, sealing_lines(), window_sec=3600.0,
            crossing_listener=bridge.note_crossing, carton_counts=bridge,
        )
        cross(windows.counter_for("cam-a"))
        cross(windows.counter_for("cam-b"))
        windows.poll(0.0, WALL0)
        snapshot = windows.close(10.0, WALL1)
        self.assertIsNotNone(snapshot)
        self.assertEqual(snapshot.cartons_sealed, 1)
        self.assertEqual(bridge.counts().cartons, 1)
        # The next window starts from the committed baseline: nothing
        # new crossed, so nothing new is reported.
        snapshot = windows.close(20.0, WALL2)
        self.assertEqual(snapshot.cartons_sealed, 0)

    def test_without_the_bridge_the_same_setup_double_counts(self):
        poster = FakePoster()
        windows = ProductionWindows(poster, sealing_lines(), window_sec=3600.0)
        cross(windows.counter_for("cam-a"))
        cross(windows.counter_for("cam-b"))
        windows.poll(0.0, WALL0)
        snapshot = windows.close(10.0, WALL1)
        self.assertEqual(snapshot.cartons_sealed, 2)

    def test_a_refused_window_keeps_the_swarm_figure(self):
        bridge = make_bridge(sealed_points=("P3",))
        poster = FakePoster(accept=False)
        windows = ProductionWindows(
            poster, sealing_lines(), window_sec=3600.0,
            crossing_listener=bridge.note_crossing, carton_counts=bridge,
        )
        cross(windows.counter_for("cam-a"))
        windows.poll(0.0, WALL0)
        self.assertIsNone(windows.close(10.0, WALL1))  # refused: window stays open
        poster.accept = True
        snapshot = windows.close(20.0, WALL2)
        self.assertEqual(snapshot.cartons_sealed, 1)


# ----------------------------------------------------------------------
# Replay idempotency through the live path
# ----------------------------------------------------------------------
class RestoreReplayTests(unittest.TestCase):
    def test_rebuilt_bridge_restores_counts_and_reobservation_is_a_duplicate(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = swarm_config(swarm_store_dir=tmp)
            bridge = bridge_from_config(config, embedder=FixedEmbedder())
            bridge._clock = Clock()
            bridge.observe_camera("cam-a", FRAME, [person()], [])
            bridge.note_violation("cam-a", "evt-1", 1, "zone-1")
            before = bridge.counts()
            self.assertEqual(before.persons, 1)
            self.assertEqual(before.violations_by_zone, {"zone-1": 1})

            rebuilt = bridge_from_config(config, embedder=FixedEmbedder())
            self.assertIsNotNone(rebuilt)
            restored = rebuilt.counts()
            self.assertEqual(restored.persons, before.persons)
            self.assertEqual(restored.violations_by_zone, before.violations_by_zone)

            # A replacement agent re-observing the same live track emits
            # the same sighting event id: a duplicate, counts unmoved.
            rebuilt._clock = Clock()
            rebuilt.observe_camera("cam-a", FRAME, [person()], [])
            self.assertEqual(rebuilt.counts().persons, 1)
            store = FolderEventStore(tmp)
            self.assertEqual(len(store.events()), 2)  # sighting + violation, once each

    def test_coordinator_from_config_restores_a_populated_store(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = swarm_config(swarm_store_dir=tmp)
            first = coordinator_from_config(config)
            first.ingest(person_event())
            second = coordinator_from_config(config)
            self.assertEqual(second.counts().persons, 1)
            result = second.ingest(person_event())
            self.assertTrue(result.duplicate)


def person_event():
    from worker.swarm.events import SwarmEvent

    return SwarmEvent(
        event_id="sw-cam-a-t1g1-sighting",
        site_id="site-1",
        camera_id="cam-a",
        agent_id="worker-1",
        local_track_id="t1g1",
        subject_kind="person",
        kind="sighting",
        observed_at=T0,
        embedding=(1.0, 0.0, 0.0),
    )


# ----------------------------------------------------------------------
# Floor-point wiring (zones v2 evaluator -> bridge provider)
# ----------------------------------------------------------------------
def vehicle(track_id=7):
    return Detection(100, 50, 300, 200, "forklift", 0.9, 0, track_id=track_id)


def make_bridge_with_floor(floor_point, store=None):
    coordinator = Coordinator(
        settings=SwarmConfig(),
        topology=CameraTopology(overlaps={("cam-a", "cam-b")}),
        store=store or InMemoryEventStore(),
    )
    return SwarmBridge(
        coordinator,
        site_id="site-1",
        agent_id="worker-1",
        embedder=FixedEmbedder(),
        clock=Clock(),
        floor_point=floor_point,
    )


class FloorPointWiringTests(unittest.TestCase):
    def test_sighting_carries_the_provider_floor_point(self):
        store = InMemoryEventStore()
        bridge = make_bridge_with_floor(lambda camera_id, det: (3.0, 4.0), store=store)
        bridge.observe_camera("cam-a", FRAME, [person()], [])
        sightings = [e for e in store.events() if e.kind == "sighting"]
        self.assertEqual(len(sightings), 1)
        self.assertEqual(sightings[0].floor_position, (3.0, 4.0))

    def test_vehicle_sightings_merge_only_with_floor_positions(self):
        # No provider: vehicles carry no embedding and no position, so
        # the coordinator has nothing to merge on — two sightings stay
        # two vehicles, exactly the pre-wiring behaviour.
        bare = make_bridge_with_floor(None)
        bare.observe_camera("cam-a", FRAME, [], [vehicle(track_id=7)])
        bare.observe_camera("cam-b", FRAME, [], [vehicle(track_id=9)])
        self.assertEqual(bare.counts().vehicles, 2)

        # Same physical spot from both cameras, through the provider:
        # the null-embedding fallback (topology + time + floor
        # proximity) merges them into one vehicle.
        wired = make_bridge_with_floor(lambda camera_id, det: (5.0, 6.0))
        wired.observe_camera("cam-a", FRAME, [], [vehicle(track_id=7)])
        wired.observe_camera("cam-b", FRAME, [], [vehicle(track_id=9)])
        self.assertEqual(wired.counts().vehicles, 1)

    def test_bridge_factory_passes_the_floor_point_through(self):
        consulted = []

        def provider(camera_id, det):
            consulted.append(camera_id)
            return (5.0, 6.0)

        bridge = bridge_from_config(
            swarm_config(), embedder=FixedEmbedder(), floor_point=provider
        )
        self.assertIsNotNone(bridge)
        bridge.observe_camera("cam-a", FRAME, [], [vehicle(track_id=7)])
        bridge.observe_camera("cam-b", FRAME, [], [vehicle(track_id=9)])
        self.assertEqual(consulted, ["cam-a", "cam-b"])
        self.assertEqual(bridge.counts().vehicles, 1)

    def test_evaluator_projection_and_supervisor_provider(self):
        from worker.floor_zones import FloorZoneEvaluator
        from worker.pipeline import AIWorkerSupervisor
        from worker.zones_sync.client import FloorPlanStore
        from worker.zones_sync.plan import CalibrationSpec, FloorPlan

        # 0.01 m per pixel on both axes: foot point of the detection
        # (bottom-centre (200, 200)) lands at (2.0, 2.0) metres.
        homography = np.array(
            [[0.01, 0.0, 0.0], [0.0, 0.01, 0.0], [0.0, 0.0, 1.0]]
        )
        plan = FloorPlan(
            version="v1",
            zones=(),
            doors=(),
            calibrations={
                "cam-a": CalibrationSpec(
                    camera_id="cam-a", correspondences=(), homography=homography
                )
            },
        )
        store = FloorPlanStore()
        store.swap(plan)
        evaluator = FloorZoneEvaluator("cam-a", store)
        # A calibration-only plan runs no zone engine, yet the
        # projection is available — that is the swarm contract.
        self.assertFalse(evaluator.active)
        self.assertEqual(evaluator.floor_point_for(person()), (2.0, 2.0))

        uncalibrated = FloorZoneEvaluator("cam-b", store)
        self.assertIsNone(uncalibrated.floor_point_for(person()))

        supervisor = AIWorkerSupervisor.__new__(AIWorkerSupervisor)
        supervisor._floor_evaluators = {"cam-a": evaluator}
        self.assertEqual(supervisor._swarm_floor_point("cam-a", person()), (2.0, 2.0))
        self.assertIsNone(supervisor._swarm_floor_point("cam-b", person()))


if __name__ == "__main__":
    unittest.main()
