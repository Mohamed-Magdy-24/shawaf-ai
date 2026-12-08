import os
import sys
import unittest
from pathlib import Path
from datetime import datetime, timezone

# Ensure worker package is in sys.path
_worker_root = str(Path(__file__).resolve().parent.parent)
if _worker_root not in sys.path:
    sys.path.insert(0, _worker_root)

from worker.rules import (
    point_in_polygon,
    check_bbox_intrusion,
    generate_relative_snapshot_path,
    IntrusionRuleEvaluator
)
from worker.inference import Detection

class TestSafetyRules(unittest.TestCase):
    def setUp(self):
        # A square polygon from (100, 100) to (300, 300)
        self.polygon = [(100.0, 100.0), (300.0, 100.0), (300.0, 300.0), (100.0, 300.0)]

    def test_point_inside_polygon(self):
        self.assertTrue(point_in_polygon((200.0, 200.0), self.polygon))
        self.assertTrue(point_in_polygon((150.0, 150.0), self.polygon))

    def test_point_outside_polygon(self):
        self.assertFalse(point_in_polygon((50.0, 50.0), self.polygon))
        self.assertFalse(point_in_polygon((400.0, 200.0), self.polygon))
        self.assertFalse(point_in_polygon((200.0, 350.0), self.polygon))

    def test_bbox_footpoint_intrusion(self):
        # Bbox: x1=180, y1=150, x2=220, y2=250 -> footpoint=(200, 250) inside
        bbox_inside = (180.0, 150.0, 220.0, 250.0)
        self.assertTrue(check_bbox_intrusion(bbox_inside, self.polygon))

        # Bbox: x1=10, y1=10, x2=50, y2=80 -> footpoint=(30, 80) outside
        bbox_outside = (10.0, 10.0, 50.0, 80.0)
        self.assertFalse(check_bbox_intrusion(bbox_outside, self.polygon))

    def test_relative_snapshot_path_format(self):
        dt = datetime(2026, 11, 18, 14, 0, 0, tzinfo=timezone.utc)
        path = generate_relative_snapshot_path("BNF", "evt-uuid-1234", dt)
        self.assertEqual(path, "BNF/2026/11/18/evt-uuid-1234.jpg")

    def test_relative_snapshot_path_rejects_traversal_ids(self):
        # Site ids arrive from the first authenticated control request and
        # are otherwise unconstrained: one carrying a separator or '..'
        # would place evidence outside the snapshot base directory.
        dt = datetime(2026, 11, 18, 14, 0, 0, tzinfo=timezone.utc)
        for site_id, event_id in (
            ("../escape", "evt-1"), ("a/b", "evt-1"), ("a\\b", "evt-1"), ("", "evt-1"),
            ("BNF", "../evt"), ("BNF", "a/b"), ("BNF", ""),
        ):
            with self.assertRaises(ValueError, msg=(site_id, event_id)):
                generate_relative_snapshot_path(site_id, event_id, dt)

    def test_save_evidence_snapshot_refuses_a_path_escaping_the_base(self):
        import tempfile

        import numpy as np

        from worker.rules import save_evidence_snapshot

        frame = np.zeros((8, 8, 3), dtype=np.uint8)
        with tempfile.TemporaryDirectory() as base:
            with self.assertRaises(ValueError):
                save_evidence_snapshot(frame, base, "../escape.jpg")
            self.assertFalse(os.path.exists(os.path.join(os.path.dirname(base), "escape.jpg")))

    def test_one_alert_per_track_per_episode(self):
        ev = IntrusionRuleEvaluator("BNF", "cam-01", "zone-01", self.polygon,
                                    cooldown_sec=60.0, episode_gap_sec=8.0, min_gap_sec=10.0)
        inside = Detection(x1=180.0, y1=150.0, x2=220.0, y2=250.0, label="person", confidence=0.95, class_id=0, track_id=1)
        outside = Detection(x1=10.0, y1=10.0, x2=50.0, y2=80.0, label="person", confidence=0.9, class_id=0, track_id=2)

        first = ev.evaluate([inside, outside], now_mono=10.0)
        self.assertEqual([d.track_id for d in first], [1])
        # The same person standing in the zone for a minute: no more alerts.
        for t in range(11, 71):
            self.assertEqual(ev.evaluate([inside], now_mono=float(t)), [])
        self.assertTrue(ev.occupied(70.0))
        self.assertFalse(ev.occupied(90.0))
        # Leaves, comes back after the cooldown: a new episode alerts again.
        again = ev.evaluate([inside], now_mono=100.0)
        self.assertEqual([d.track_id for d in again], [1])

    def test_reentry_within_cooldown_is_suppressed(self):
        ev = IntrusionRuleEvaluator("BNF", "cam-01", "zone-01", self.polygon, cooldown_sec=60.0)
        inside = Detection(x1=180.0, y1=150.0, x2=220.0, y2=250.0, label="person", confidence=0.95, class_id=0, track_id=1)
        self.assertEqual(len(ev.evaluate([inside], now_mono=10.0)), 1)
        self.assertEqual(ev.evaluate([inside], now_mono=30.0), [])  # left for 20s then back, still in cooldown

    def test_two_people_alert_separately_but_not_within_min_gap(self):
        ev = IntrusionRuleEvaluator("BNF", "cam-01", "zone-01", self.polygon, cooldown_sec=60.0, min_gap_sec=10.0)
        a = Detection(x1=180.0, y1=150.0, x2=220.0, y2=250.0, label="person", confidence=0.9, class_id=0, track_id=1)
        b = Detection(x1=181.0, y1=150.0, x2=221.0, y2=250.0, label="person", confidence=0.9, class_id=0, track_id=2)
        self.assertEqual(len(ev.evaluate([a], now_mono=10.0)), 1)
        self.assertEqual(ev.evaluate([a, b], now_mono=12.0), [])      # id swap/second person inside min gap
        self.assertEqual([d.track_id for d in ev.evaluate([a, b], now_mono=25.0)], [2])

if __name__ == '__main__':
    unittest.main()
