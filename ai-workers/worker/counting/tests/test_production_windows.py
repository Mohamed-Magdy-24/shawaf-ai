"""Pipeline integration for the counting core: config parsing, feeding
LineCounters from detector output, and window assembly/submit/reset.

The frame-feeding tests use synthetic detections moving across a line the
way items move on a conveyor: small steps, so the item tracker keeps the
id, and a foot point that crosses the line exactly once.
"""
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

from worker.counting.production import (
    DEFAULT_WINDOW_SEC,
    CameraProductionCounter,
    ProductionLineSpec,
    ProductionWindows,
    parse_production_lines,
    parse_window_sec,
)

WALL0 = datetime(2026, 12, 7, 8, 0, tzinfo=timezone.utc)

# A horizontal line across the middle of the picture, directed left ->
# right, so items travelling downwards (+y) cross negative -> positive:
# FORWARD, the production direction.
RAW_SPEC = ProductionLineSpec(
    role="raw_cakes",
    line=((0.0, 0.5), (1.0, 0.5)),
    classes=("raw_cake",),
)
CARTON_SPEC = ProductionLineSpec(
    role="cartons_sealed",
    line=((0.0, 0.5), (1.0, 0.5)),
    classes=("carton",),
)


def det(label, cx, y2, w=200.0, h=300.0):
    """A detection in a 1000x1000 frame, given by centre-x and bottom-y."""
    return SimpleNamespace(
        x1=cx - w / 2, y1=y2 - h, x2=cx + w / 2, y2=y2,
        label=label, confidence=0.9, class_id=0, track_id=-1,
    )


# Foot-point path of one crossing: steps small enough for the IoU tracker
# to keep the id, and never landing inside the line's deadband (0.48..0.52),
# so one frame step straddles the line — the crossing the LineCounter
# believes. Line at 0.50.
DOWN = (300.0, 370.0, 440.0, 560.0, 640.0)
UP = tuple(reversed(DOWN))


def cross(counter, label="raw_cake", cx=500.0, path=DOWN, t0=0.0):
    """Walk one item across the line in tracked steps."""
    for i, y2 in enumerate(path):
        counter.update(t0 + float(i) * 0.1, [det(label, cx, y2)], 1000, 1000)


class FakePoster:
    """The poster's custody contract, without any HTTP."""

    def __init__(self, enabled=True, accept=True):
        self.enabled = enabled
        self.accept = accept
        self.calls = []

    def submit(self, snapshot, window_start, window_end):
        self.calls.append((snapshot, window_start, window_end))
        return self.accept


class ParseProductionLinesTests(unittest.TestCase):
    def test_valid_json_with_defaults(self):
        raw = '{"cam-1": [{"role": "raw_cakes", "line": [0, 0.5, 1, 0.5]}]}'
        specs = parse_production_lines(raw)
        self.assertEqual(list(specs), ["cam-1"])
        spec = specs["cam-1"][0]
        self.assertEqual(spec.role, "raw_cakes")
        self.assertEqual(spec.classes, ("raw_cake",))  # role default
        self.assertEqual(spec.line, ((0.0, 0.5), (1.0, 0.5)))

    def test_classes_and_tuning_overrides(self):
        raw = {"cam-9": [{"role": "bags", "line": [0.1, 0.2, 0.9, 0.2],
                          "classes": ["Bag", "pouch"], "deadband": 0.05, "max_jump": 0.2}]}
        spec = parse_production_lines(raw)["cam-9"][0]
        self.assertEqual(spec.classes, ("bag", "pouch"))
        self.assertEqual(spec.deadband, 0.05)
        self.assertEqual(spec.max_jump, 0.2)

    def test_invalid_entries_are_skipped_not_fatal(self):
        raw = {"cam-1": [
            {"role": "nonsense", "line": [0, 0.5, 1, 0.5]},
            {"role": "bags", "line": [0, 0.5, 1, 1.5]},       # outside 0..1
            {"role": "bags", "line": [0.5, 0.5, 0.5, 0.5]},   # degenerate
            {"role": "bags", "line": [0, 0.5, 1, 0.5]},       # the valid one
        ]}
        specs = parse_production_lines(raw)
        self.assertEqual(len(specs["cam-1"]), 1)
        self.assertEqual(specs["cam-1"][0].role, "bags")

    def test_empty_and_broken_config_disable_cleanly(self):
        self.assertEqual(parse_production_lines(""), {})
        self.assertEqual(parse_production_lines(None), {})
        self.assertEqual(parse_production_lines("{not json"), {})
        self.assertEqual(parse_production_lines('["not", "a", "map"]'), {})

    def test_out_of_range_tuning_disables_the_line(self):
        # Coordinates are normalised 0..1: a deadband near the frame size can
        # never commit a side (the line silently counts zero forever) and a
        # max_jump beyond the frame diagonal only disables teleport
        # rejection. Both are configuration errors and disable the line.
        for raw in (
            {"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "deadband": 1.5}]},
            {"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "max_jump": 9.0}]},
        ):
            self.assertEqual(parse_production_lines(raw), {}, raw)

    def test_boundary_tuning_is_accepted(self):
        raw = {"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "deadband": 0.25, "max_jump": 2.0}]}
        self.assertEqual(len(parse_production_lines(raw)["cam-1"]), 1)

    def test_non_finite_tuning_disables_the_line(self):
        # Python's JSON decoder accepts NaN/Infinity literals, and NaN fails
        # every range comparison — without an explicit finiteness check the
        # value would reach the LineCounter and silently corrupt counting
        # instead of disabling the line.
        for raw in (
            '{"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "deadband": NaN}]}',
            '{"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "max_jump": NaN}]}',
            '{"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "max_jump": Infinity}]}',
            {"cam-1": [{"role": "bags", "line": [0, 0.5, 1, 0.5], "deadband": float("inf")}]},
        ):
            self.assertEqual(parse_production_lines(raw), {}, raw)


class ParseWindowSecTests(unittest.TestCase):
    def test_valid_cadence_passes_through(self):
        self.assertEqual(parse_window_sec(3600.0), 3600.0)
        self.assertEqual(parse_window_sec(60), 60.0)
        self.assertEqual(parse_window_sec("120"), 120.0)

    def test_unusable_cadence_falls_back_to_default(self):
        # Zero/negative would make ProductionWindows raise inside the
        # supervisor constructor and take the whole worker down; NaN would
        # never let a window close. Both must degrade to the default.
        for raw in (0, 0.0, -5, float("nan"), float("inf"), "abc", None, ""):
            self.assertEqual(parse_window_sec(raw), DEFAULT_WINDOW_SEC, raw)

    def test_tiny_positive_cadence_falls_back_to_default(self):
        # A sub-second cadence would close (and POST) a window on
        # essentially every frame, flooding edged with snapshots.
        for raw in (0.001, 1, 4.9):
            self.assertEqual(parse_window_sec(raw), DEFAULT_WINDOW_SEC, raw)
        self.assertEqual(parse_window_sec(5), 5.0)


class CameraProductionCounterTests(unittest.TestCase):
    def test_synthetic_crossing_counts_once(self):
        counter = CameraProductionCounter([RAW_SPEC])
        cross(counter)
        self.assertEqual(counter.totals(), {"raw_cakes": 1})
        # Standing beyond the line must not recount.
        counter.update(1.0, [det("raw_cake", 500.0, 700.0)], 1000, 1000)
        self.assertEqual(counter.totals(), {"raw_cakes": 1})

    def test_unconfigured_labels_are_ignored(self):
        counter = CameraProductionCounter([RAW_SPEC])
        cross(counter, label="person")
        cross(counter, label="carton")
        self.assertEqual(counter.totals(), {"raw_cakes": 0})

    def test_reverse_crossing_nets_out(self):
        counter = CameraProductionCounter([RAW_SPEC])
        cross(counter)
        cross(counter, path=UP, t0=2.0)  # walk back up across the line
        self.assertEqual(counter.totals(), {"raw_cakes": 0})


class ProductionWindowsTests(unittest.TestCase):
    def make_windows(self, poster, window_sec=10.0):
        return ProductionWindows(
            poster,
            {"cam-raw": [RAW_SPEC], "cam-carton": [CARTON_SPEC]},
            window_sec=window_sec,
        )

    def test_window_assembly_from_synthetic_crossings(self):
        poster = FakePoster()
        windows = self.make_windows(poster)
        raw = windows.counter_for("cam-raw")
        cartons = windows.counter_for("cam-carton")
        for k in range(3):
            cross(raw, cx=300.0 + 200.0 * k)
        for k in range(2):
            cross(cartons, label="carton", cx=400.0 + 200.0 * k)

        self.assertIsNone(windows.poll(0.0, WALL0))  # opens the window
        self.assertIsNone(windows.poll(5.0, WALL0 + timedelta(seconds=5)))
        snapshot = windows.poll(11.0, WALL0 + timedelta(seconds=11))
        self.assertIsNotNone(snapshot)
        self.assertEqual(snapshot.raw_cakes, 3)
        self.assertEqual(snapshot.cartons_sealed, 2)
        self.assertEqual(snapshot.bags, 0)
        self.assertEqual(snapshot.raw_rejects, 0)
        self.assertEqual(snapshot.packing_rejects, 0)
        # The poster received exactly this window, with its bounds.
        self.assertEqual(len(poster.calls), 1)
        posted, start, end = poster.calls[0]
        self.assertEqual(posted.raw_cakes, 3)
        self.assertEqual(start, WALL0)
        self.assertEqual(end, WALL0 + timedelta(seconds=11))
        # Counters reset after the accepted handoff.
        self.assertEqual(raw.totals(), {"raw_cakes": 0})
        self.assertEqual(cartons.totals(), {"cartons_sealed": 0})

    def test_refused_submit_keeps_counts_and_window_open(self):
        poster = FakePoster(accept=False)
        windows = self.make_windows(poster)
        raw = windows.counter_for("cam-raw")
        cross(raw)
        windows.poll(0.0, WALL0)
        refused = windows.poll(11.0, WALL0 + timedelta(seconds=11))
        self.assertIsNone(refused)
        self.assertEqual(len(poster.calls), 1)
        self.assertEqual(raw.totals(), {"raw_cakes": 1})  # nothing lost

        cross(raw, cx=200.0)  # one more cake, in the same still-open window
        poster.accept = True
        snapshot = windows.poll(12.0, WALL0 + timedelta(seconds=12))
        self.assertIsNotNone(snapshot)
        self.assertEqual(snapshot.raw_cakes, 2)  # both cakes, exactly once
        self.assertEqual(len(poster.calls), 2)
        self.assertEqual(poster.calls[1][1], WALL0)  # window start never moved
        self.assertEqual(raw.totals(), {"raw_cakes": 0})

    def test_disabled_config_is_a_no_op(self):
        poster = FakePoster()
        windows = ProductionWindows(poster, {}, window_sec=10.0)
        self.assertFalse(windows.enabled)
        self.assertIsNone(windows.counter_for("cam-raw"))
        self.assertIsNone(windows.poll(0.0, WALL0))
        self.assertIsNone(windows.poll(100.0, WALL0 + timedelta(seconds=100)))
        self.assertIsNone(windows.close(100.0, WALL0 + timedelta(seconds=100)))
        self.assertEqual(poster.calls, [])

    def test_unconfigured_poster_closes_locally(self):
        poster = FakePoster(enabled=False)
        windows = self.make_windows(poster)
        raw = windows.counter_for("cam-raw")
        cross(raw)
        windows.poll(0.0, WALL0)
        snapshot = windows.poll(11.0, WALL0 + timedelta(seconds=11))
        self.assertIsNotNone(snapshot)
        self.assertEqual(snapshot.raw_cakes, 1)
        self.assertEqual(poster.calls, [])  # nothing posted, figures logged
        self.assertEqual(raw.totals(), {"raw_cakes": 0})  # still reset

    def test_close_forces_a_partial_window(self):
        poster = FakePoster()
        windows = self.make_windows(poster)
        raw = windows.counter_for("cam-raw")
        cross(raw)
        windows.poll(0.0, WALL0)
        snapshot = windows.close(3.0, WALL0 + timedelta(seconds=3))
        self.assertIsNotNone(snapshot)
        self.assertEqual(snapshot.raw_cakes, 1)
        self.assertEqual(len(poster.calls), 1)


if __name__ == "__main__":
    unittest.main()
