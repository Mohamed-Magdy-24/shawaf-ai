"""Tests for worker.zones_v2.doors. Run with pytest or unittest."""
import unittest

from worker.zones_v2.doors import Door, LineSegment

OUTSIDE_PT = (2.0, -2.0)
BETWEEN_PT = (2.0, 0.5)
INSIDE_PT = (2.0, 3.0)


def make_door(**kwargs):
    # Tripwires across a 4 m doorway: outer at y=0, inner at y=1,
    # the building interior is the +y side.
    return Door(
        door_id="door-1",
        outer_line=LineSegment((0.0, 0.0), (4.0, 0.0)),
        inner_line=LineSegment((0.0, 1.0), (4.0, 1.0)),
        inside_point=(2.0, 5.0),
        **kwargs,
    )


def walk(door, track_id, steps):
    """steps: list of (point, now). Returns every event produced."""
    events = []
    for point, now in steps:
        events.extend(door.update(track_id, point, now))
    return events


class ApproachTest(unittest.TestCase):
    def test_approach_is_logged_but_is_not_an_entry(self):
        door = make_door()
        events = walk(door, 1, [
            (OUTSIDE_PT, 0.0),
            (BETWEEN_PT, 1.0),
            (OUTSIDE_PT, 2.5),   # turned back at the door
        ])
        self.assertEqual([e.kind for e in events], ["approach"])

    def test_walking_past_the_door_does_nothing(self):
        door = make_door()
        events = walk(door, 1, [
            ((0.5, -2.0), 0.0),
            ((3.5, -2.0), 1.0),
        ])
        self.assertEqual(events, [])


class EntryExitTest(unittest.TestCase):
    def test_entry_crosses_both_lines_in_order(self):
        door = make_door()
        events = walk(door, 1, [
            (OUTSIDE_PT, 0.0),
            (BETWEEN_PT, 1.0),
            (INSIDE_PT, 2.0),
        ])
        self.assertEqual([e.kind for e in events], ["entry"])
        self.assertEqual(events[0].track_id, 1)
        self.assertFalse(events[0].tailgate)

    def test_exit_is_the_reverse_crossing(self):
        door = make_door()
        events = walk(door, 1, [
            (INSIDE_PT, 0.0),    # first seen inside: no event by itself
            (BETWEEN_PT, 1.0),
            (OUTSIDE_PT, 2.0),
        ])
        self.assertEqual([e.kind for e in events], ["exit"])

    def test_fast_crossing_between_samples_still_counts(self):
        door = make_door()
        events = walk(door, 1, [
            (OUTSIDE_PT, 0.0),
            (INSIDE_PT, 0.4),    # both lines crossed within one sample gap
        ])
        self.assertEqual([e.kind for e in events], ["entry"])


class TailgatingTest(unittest.TestCase):
    def test_two_tracks_two_entries_second_one_flagged(self):
        door = make_door(badge_controlled=True)
        first = walk(door, 1, [
            (OUTSIDE_PT, 0.0),
            (BETWEEN_PT, 1.0),
            (INSIDE_PT, 2.0),
        ])
        second = walk(door, 2, [
            (OUTSIDE_PT, 0.6),
            (BETWEEN_PT, 1.6),
            (INSIDE_PT, 2.8),    # 0.8 s behind the first entry
        ])
        entries = [e for e in first + second if e.kind == "entry"]
        self.assertEqual(len(entries), 2)  # counted per track, not per blob
        self.assertFalse(entries[0].tailgate)
        self.assertTrue(entries[1].tailgate)
        self.assertTrue(entries[1].tailgate_alert)  # badge door: 2 entries, 1 badge

    def test_late_second_entry_is_not_tailgating(self):
        door = make_door(badge_controlled=True)
        walk(door, 1, [(OUTSIDE_PT, 0.0), (BETWEEN_PT, 1.0), (INSIDE_PT, 2.0)])
        events = walk(door, 2, [(OUTSIDE_PT, 8.0), (BETWEEN_PT, 9.0), (INSIDE_PT, 10.0)])
        self.assertEqual([e.kind for e in events], ["entry"])
        self.assertFalse(events[0].tailgate)
        self.assertFalse(events[0].tailgate_alert)


class LoiteringTest(unittest.TestCase):
    def test_standing_between_the_lines_reports_loitering_once(self):
        door = make_door()  # default loiter threshold: 10 s
        events = walk(door, 1, [
            (OUTSIDE_PT, 0.0),
            (BETWEEN_PT, 1.0),
            (BETWEEN_PT, 5.0),
            (BETWEEN_PT, 11.5),  # 10.5 s between the lines
            (BETWEEN_PT, 20.0),  # still there: no repeat report
        ])
        self.assertEqual([e.kind for e in events], ["loitering"])


if __name__ == "__main__":
    unittest.main()
