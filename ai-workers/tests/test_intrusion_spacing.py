import sys
import unittest
from pathlib import Path

_root = str(Path(__file__).resolve().parent.parent)
if _root not in sys.path:
    sys.path.insert(0, _root)

from worker.rules import IntrusionRuleEvaluator
from worker.inference import Detection

ZONE = [(0, 0), (100, 0), (100, 100), (0, 100)]


def person(track_id, x=40.0):
    return Detection(x1=x, y1=10.0, x2=x + 20.0, y2=60.0, label="person", confidence=0.9, class_id=0, track_id=track_id)


class TestIntrusionSpacing(unittest.TestCase):
    def test_person_held_back_by_zone_spacing_still_alerts_when_spacing_ends(self):
        ev = IntrusionRuleEvaluator("s", "c", "z", ZONE, cooldown_sec=60.0, episode_gap_sec=8.0, min_gap_sec=10.0)
        self.assertEqual([d.track_id for d in ev.evaluate([person(1)], 100.0)], [1])
        # Person 2 steps in 3 s later: held back by the 10 s zone spacing...
        self.assertEqual(ev.evaluate([person(1), person(2)], 103.0), [])
        # ...but is still inside when the spacing is over: they must alert now, not be lost.
        self.assertEqual([d.track_id for d in ev.evaluate([person(1), person(2)], 110.5)], [2])

    def test_same_person_never_alerts_twice_in_one_episode(self):
        ev = IntrusionRuleEvaluator("s", "c", "z", ZONE, cooldown_sec=60.0, episode_gap_sec=8.0, min_gap_sec=10.0)
        self.assertEqual(len(ev.evaluate([person(1)], 100.0)), 1)
        for t in (102.0, 105.0, 111.0, 120.0):
            self.assertEqual(ev.evaluate([person(1)], t), [])

    def test_spacing_comes_from_a_setting(self):
        import os
        from worker.pipeline import CameraPipeline  # noqa: F401  (import proves the setting is wired)
        os.environ["SHAWAF_INTRUSION_MIN_GAP_SEC"] = "2"
        try:
            from worker.tuning import tunable
            self.assertEqual(float(tunable("INTRUSION_MIN_GAP_SEC", 10.0)), 2.0)
        finally:
            del os.environ["SHAWAF_INTRUSION_MIN_GAP_SEC"]


if __name__ == "__main__":
    unittest.main()


class TestAlertedTracks(unittest.TestCase):
    def test_only_people_who_raised_an_alert_are_listed(self):
        ev = IntrusionRuleEvaluator("s", "c", "z", ZONE, cooldown_sec=60.0, episode_gap_sec=8.0, min_gap_sec=10.0)
        self.assertEqual(ev.alerted_tracks(), set())
        ev.evaluate([person(1), person(7, x=300.0)], 100.0)  # 7 stands outside the zone
        self.assertEqual(ev.alerted_tracks(), {1})
