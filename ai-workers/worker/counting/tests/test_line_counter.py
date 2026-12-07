import unittest

from worker.counting.line_counter import FORWARD, REVERSE, LineCounter

# A horizontal counting line, in floor metres. For the directed line
# (0,0.5) -> (1,0.5), side(p) = py - 0.5, so items travelling in +y cross
# from the negative side to the positive side: that is FORWARD.
LINE = ((0.0, 0.5), (1.0, 0.5))


def feed(counter, now, tracks):
    return counter.update(now, tracks)


class LineCounterTests(unittest.TestCase):
    def setUp(self):
        self.counter = LineCounter(LINE, deadband=0.03, max_jump=0.4)

    def cross(self, tid=1, cls="carton"):
        """Walk one track across the line in three frames."""
        feed(self.counter, 0.0, {tid: (cls, (0.5, 0.30))})
        feed(self.counter, 0.1, {tid: (cls, (0.5, 0.45))})
        return feed(self.counter, 0.2, {tid: (cls, (0.5, 0.60))})

    def test_directed_crossing_counts_once_per_track(self):
        events = self.cross()
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].direction, FORWARD)
        self.assertEqual(events[0].class_name, "carton")
        # Further frames on the far side must not recount.
        feed(self.counter, 0.3, {1: ("carton", (0.5, 0.70))})
        feed(self.counter, 0.4, {1: ("carton", (0.5, 0.80))})
        self.assertEqual(self.counter.count("carton", FORWARD), 1)
        self.assertEqual(self.counter.count("carton", REVERSE), 0)

    def test_reverse_crossing_counted_in_reverse(self):
        self.cross()
        feed(self.counter, 0.3, {1: ("carton", (0.5, 0.52))})  # inside deadband
        events = feed(self.counter, 0.4, {1: ("carton", (0.5, 0.30))})
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].direction, REVERSE)
        self.assertEqual(self.counter.net("carton"), 0)

    def test_approach_and_retreat_counts_nothing(self):
        feed(self.counter, 0.0, {1: ("bag", (0.5, 0.30))})
        feed(self.counter, 0.1, {1: ("bag", (0.5, 0.42))})
        feed(self.counter, 0.2, {1: ("bag", (0.5, 0.46))})  # close, no cross
        feed(self.counter, 0.3, {1: ("bag", (0.5, 0.40))})  # retreat
        feed(self.counter, 0.4, {1: ("bag", (0.5, 0.25))})
        self.assertEqual(self.counter.totals(), {})

    def test_jitter_on_the_line_does_not_recount(self):
        self.cross()
        # Oscillate within the deadband around the line for a while.
        t = 0.3
        for y in (0.51, 0.49, 0.52, 0.48, 0.51, 0.50):
            feed(self.counter, t, {1: ("carton", (0.5, y))})
            t += 0.1
        self.assertEqual(self.counter.count("carton", FORWARD), 1)
        self.assertEqual(self.counter.count("carton", REVERSE), 0)

    def test_crossing_line_extension_beyond_segment_does_not_count(self):
        # Track crosses y=0.5 at x=1.5, past the end of the line segment.
        feed(self.counter, 0.0, {1: ("carton", (1.5, 0.30))})
        feed(self.counter, 0.1, {1: ("carton", (1.5, 0.45))})
        events = feed(self.counter, 0.2, {1: ("carton", (1.5, 0.60))})
        self.assertEqual(events, [])
        self.assertEqual(self.counter.totals(), {})

    def test_teleport_across_line_is_an_id_switch_not_a_crossing(self):
        feed(self.counter, 0.0, {1: ("raw_cake", (0.5, 0.05))})
        # One-frame jump of 0.9 (> max_jump 0.4): not a walk across.
        events = feed(self.counter, 0.1, {1: ("raw_cake", (0.5, 0.95))})
        self.assertEqual(events, [])
        self.assertEqual(self.counter.totals(), {})

    def test_classes_are_tallied_separately(self):
        self.cross(tid=1, cls="carton")
        self.cross(tid=2, cls="bag")
        self.cross(tid=3, cls="raw_cake")
        totals = self.counter.totals()
        self.assertEqual(totals["carton"][FORWARD], 1)
        self.assertEqual(totals["bag"][FORWARD], 1)
        self.assertEqual(totals["raw_cake"][FORWARD], 1)

    def test_two_tracks_crossing_count_two(self):
        feed(self.counter, 0.0, {1: ("carton", (0.3, 0.30)), 2: ("carton", (0.7, 0.30))})
        feed(self.counter, 0.1, {1: ("carton", (0.3, 0.45)), 2: ("carton", (0.7, 0.45))})
        events = feed(self.counter, 0.2, {1: ("carton", (0.3, 0.60)), 2: ("carton", (0.7, 0.60))})
        self.assertEqual(len(events), 2)
        self.assertEqual(self.counter.count("carton", FORWARD), 2)

    def test_vanished_track_starts_clean(self):
        feed(self.counter, 0.0, {1: ("carton", (0.5, 0.30))})
        feed(self.counter, 0.1, {})  # track lost before crossing
        feed(self.counter, 0.2, {1: ("carton", (0.5, 0.60))})  # id recycled
        self.assertEqual(self.counter.totals(), {})

    def test_degenerate_line_rejected(self):
        with self.assertRaises(ValueError):
            LineCounter(((0.5, 0.5), (0.5, 0.5)))


if __name__ == "__main__":
    unittest.main()
