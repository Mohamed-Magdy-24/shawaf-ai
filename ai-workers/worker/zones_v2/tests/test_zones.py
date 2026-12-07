"""Tests for worker.zones_v2.zones. Run with pytest or unittest."""
import unittest
from datetime import datetime

import numpy as np

from worker.zones_v2.geometry import bbox_floor_point
from worker.zones_v2.zones import (
    ScheduleWindow,
    Zone,
    ZoneEngine,
    ZoneSchedule,
    ZoneType,
)

# 100 px == 1 m, no perspective: image point (x, y) is floor (x/100, y/100).
SCALE_H = np.array([[0.01, 0.0, 0.0], [0.0, 0.01, 0.0], [0.0, 0.0, 1.0]])


def make_engine(**zone_kwargs):
    zone = Zone(zone_id="z1", zone_type=ZoneType.RESTRICTED_ENTRY,
                polygon=[(0.0, 0.0), (10.0, 0.0), (10.0, 10.0), (0.0, 10.0)],
                **zone_kwargs)
    return ZoneEngine([zone])


def feed(engine, track_id, point, times):
    events = []
    for t in times:
        events.extend(engine.update(track_id, point, t))
    return events


class FootPointMembershipTest(unittest.TestCase):
    """Zone membership follows the feet, not the bounding-box centre."""

    def setUp(self):
        # Zone covers floor x in [2, 4], y in [3, 6] (metres).
        zone = Zone(zone_id="z1", zone_type=ZoneType.RESTRICTED_ENTRY,
                    polygon=[(2.0, 3.0), (4.0, 3.0), (4.0, 6.0), (2.0, 6.0)])
        self.engine = ZoneEngine([zone])

    def test_foot_inside_centre_outside_counts_as_inside(self):
        # Tall box: centre projects to floor (3, 2.5) — outside the zone —
        # but the feet land at (3, 5), well inside it.
        bbox = (250.0, 0.0, 350.0, 500.0)
        floor_point = bbox_floor_point(SCALE_H, bbox)
        self.assertEqual(floor_point, (3.0, 5.0))
        events = feed(self.engine, 1, floor_point, [0.0, 1.0, 2.0])
        self.assertEqual([e.kind for e in events], ["entered"])
        self.assertTrue(self.engine.is_inside(1, "z1"))

    def test_foot_outside_centre_inside_counts_as_outside(self):
        # Centre projects to (3, 4) — inside the zone — but the feet are
        # at (3, 7), past the zone's far edge: no entry may be reported.
        bbox = (250.0, 100.0, 350.0, 700.0)
        floor_point = bbox_floor_point(SCALE_H, bbox)
        self.assertEqual(floor_point, (3.0, 7.0))
        events = feed(self.engine, 1, floor_point, [0.0, 1.0, 2.0, 3.0])
        self.assertEqual(events, [])
        self.assertFalse(self.engine.is_inside(1, "z1"))


class HysteresisTest(unittest.TestCase):
    def test_boundary_oscillation_never_flickers(self):
        engine = make_engine()
        # Pacing along the x=10 edge: the foot point crosses the geometric
        # boundary constantly but never leaves the +-0.3 m hysteresis band.
        events = []
        t = 0.0
        while t <= 10.0:
            x = 9.9 if int(t * 5) % 2 == 0 else 10.1
            events.extend(engine.update(7, (x, 5.0), t))
            t += 0.2
        self.assertEqual(events, [])
        self.assertFalse(engine.is_inside(7, "z1"))

        # Walking properly in: one entry, only after the 2 s dwell.
        self.assertEqual(feed(engine, 7, (5.0, 5.0), [11.0, 12.0]), [])
        entered = feed(engine, 7, (5.0, 5.0), [13.0])
        self.assertEqual([e.kind for e in entered], ["entered"])

        # Back to pacing on the edge from inside: still no exit flicker.
        events = []
        t = 14.0
        while t <= 19.0:
            x = 10.1 if int(t * 5) % 2 == 0 else 9.9
            events.extend(engine.update(7, (x, 5.0), t))
            t += 0.2
        self.assertEqual(events, [])
        self.assertTrue(engine.is_inside(7, "z1"))

        # Leaving for real: one exit after the dwell.
        self.assertEqual(feed(engine, 7, (15.0, 5.0), [20.0, 21.0]), [])
        exited = feed(engine, 7, (15.0, 5.0), [22.0])
        self.assertEqual([e.kind for e in exited], ["exited"])
        self.assertFalse(engine.is_inside(7, "z1"))

    def test_brief_crossing_is_not_an_entry(self):
        engine = make_engine()
        # In and back out within the dwell time: nothing happened.
        self.assertEqual(feed(engine, 3, (5.0, 5.0), [0.0, 1.0]), [])
        self.assertEqual(feed(engine, 3, (15.0, 5.0), [1.5, 4.0]), [])
        self.assertFalse(engine.is_inside(3, "z1"))


class ScheduleTest(unittest.TestCase):
    def test_zone_only_applies_inside_its_window(self):
        schedule = ZoneSchedule(windows=[ScheduleWindow(days=None, start_min=9 * 60, end_min=17 * 60)])
        engine = make_engine(schedule=schedule)
        inside = (5.0, 5.0)
        morning = datetime(2026, 12, 7, 10, 0)   # a Monday, inside 09:00-17:00
        evening = datetime(2026, 12, 7, 20, 0)   # outside the window
        events = []
        for t in (0.0, 1.0, 2.0):
            events.extend(engine.update(1, inside, t, when=morning))
        self.assertEqual([e.kind for e in events], ["entered"])
        events = []
        for t in (3.0, 4.0, 5.0):
            events.extend(engine.update(2, inside, t, when=evening))
        self.assertEqual(events, [])
        self.assertFalse(engine.is_inside(2, "z1"))

    def test_wrapping_window(self):
        window = ScheduleWindow(days=None, start_min=22 * 60, end_min=6 * 60)
        self.assertTrue(window.is_active(datetime(2026, 12, 7, 23, 30)))
        self.assertTrue(window.is_active(datetime(2026, 12, 8, 3, 0)))
        self.assertFalse(window.is_active(datetime(2026, 12, 8, 12, 0)))


if __name__ == "__main__":
    unittest.main()
