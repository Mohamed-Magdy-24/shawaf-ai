"""Topology and settings parsing: config-driven, fail-off, warning-loud.

Mirrors the counting package's contract tests for PRODUCTION_LINES_JSON:
malformed input yields less (or no) configuration, never an exception and
never a silently invented value.
"""
import unittest
from types import SimpleNamespace

from worker.swarm.config import coordinator_from_config, parse_swarm_settings
from worker.swarm.topology import parse_swarm_topology

TOPOLOGY_JSON = """{
  "overlaps": [["cam-4", "cam-7"], ["cam-7", "cam-9"]],
  "conveyor_links": [
    {"line_id": "line-1", "from_point": "P1", "to_point": "P2",
     "transit_min_sec": 20, "transit_max_sec": 45}
  ]
}"""


class TopologyParsingTests(unittest.TestCase):
    def test_parses_overlaps_and_links(self):
        topo = parse_swarm_topology(TOPOLOGY_JSON)
        self.assertTrue(topo)
        self.assertTrue(topo.overlaps("cam-4", "cam-7"))
        self.assertTrue(topo.overlaps("cam-7", "cam-4"))  # symmetric
        self.assertFalse(topo.overlaps("cam-4", "cam-9"))
        self.assertFalse(topo.overlaps("cam-4", "cam-4"))
        self.assertEqual(topo.neighbours("cam-7"), {"cam-4", "cam-9"})
        link = topo.conveyor_link("P1", "P2")
        self.assertIsNotNone(link)
        self.assertTrue(link.carries(20.0))
        self.assertTrue(link.carries(45.0))
        self.assertFalse(link.carries(19.9))
        self.assertFalse(link.carries(45.1))
        self.assertEqual([l.from_point for l in topo.links_into("P2")], ["P1"])

    def test_malformed_document_is_empty_topology(self):
        self.assertFalse(parse_swarm_topology("{not json"))
        self.assertFalse(parse_swarm_topology('["a", "list"]'))
        self.assertFalse(parse_swarm_topology(""))
        self.assertFalse(parse_swarm_topology(None))

    def test_bad_entries_are_skipped_not_fatal(self):
        topo = parse_swarm_topology({
            "overlaps": [["cam-1", "cam-2"], ["cam-3"], ["cam-4", "cam-4"], "junk"],
            "conveyor_links": [
                {"line_id": "line-1", "from_point": "P1", "to_point": "P2",
                 "transit_min_sec": 50, "transit_max_sec": 40},  # inverted window
                {"line_id": "line-1", "from_point": "P2", "to_point": "P3",
                 "transit_min_sec": 5, "transit_max_sec": 9},
            ],
        })
        self.assertTrue(topo.overlaps("cam-1", "cam-2"))
        self.assertIsNone(topo.conveyor_link("P1", "P2"))
        self.assertIsNotNone(topo.conveyor_link("P2", "P3"))


class SettingsParsingTests(unittest.TestCase):
    def test_defaults_when_unset(self):
        settings = parse_swarm_settings("")
        self.assertEqual(settings.heartbeat_interval_sec, 5.0)
        self.assertEqual(settings.agent_dead_after_sec, 15.0)
        self.assertEqual(settings.person_window_sec, 3.0)
        self.assertEqual(settings.person_max_distance_m, 1.5)
        self.assertEqual(settings.episode_gap_sec, 30.0)

    def test_overrides_apply_and_bad_values_are_skipped(self):
        settings = parse_swarm_settings(
            '{"person_window_sec": 4.5, "episode_gap_sec": -1, '
            '"person_max_distance_m": "wide", "nonsense_key": 3}'
        )
        self.assertEqual(settings.person_window_sec, 4.5)
        self.assertEqual(settings.episode_gap_sec, 30.0)  # negative refused
        self.assertEqual(settings.person_max_distance_m, 1.5)  # string refused

    def test_malformed_document_yields_defaults(self):
        self.assertEqual(parse_swarm_settings("{nope").person_window_sec, 3.0)
        self.assertEqual(parse_swarm_settings('["x"]').person_window_sec, 3.0)


class FactoryTests(unittest.TestCase):
    def test_disabled_or_topology_less_config_builds_nothing(self):
        base = dict(
            swarm_enabled=False, swarm_topology_json=TOPOLOGY_JSON,
            swarm_config_json="", swarm_store_dir="",
        )
        self.assertIsNone(coordinator_from_config(SimpleNamespace(**base)))
        base["swarm_enabled"] = True
        base["swarm_topology_json"] = ""
        self.assertIsNone(coordinator_from_config(SimpleNamespace(**base)))
        # A config object without the swarm fields at all is also inert.
        self.assertIsNone(coordinator_from_config(SimpleNamespace()))

    def test_enabled_config_builds_a_coordinator(self):
        config = SimpleNamespace(
            swarm_enabled=True, swarm_topology_json=TOPOLOGY_JSON,
            swarm_config_json="", swarm_store_dir="",
        )
        self.assertIsNotNone(coordinator_from_config(config))


if __name__ == "__main__":
    unittest.main()
