"""Coordinator scenarios: the dedup guarantee, exercised end to end.

Each test builds the smallest swarm that shows one property: two cameras
whose floor projections overlap (cam-4/cam-7), one conveyor line with two
count points (P1 -> P2, 20-45 s transit), and synthetic events with
hand-set positions, times and appearance embeddings. Embeddings are
small unit vectors: (1, 0, ...) is one person, a near-parallel vector is
the same person seen again, an orthogonal one is somebody else.
"""
import unittest

from worker.swarm.config import SwarmConfig
from worker.swarm.coordinator import Coordinator
from worker.swarm.events import SwarmEvent
from worker.swarm.store import InMemoryEventStore
from worker.swarm.topology import CameraTopology, ConveyorLink

T0 = 1700000000.0

EMB_A = (1.0, 0.0, 0.0)
EMB_A_AGAIN = (0.99, 0.1, 0.0)     # same person, second camera (sim ~0.995)
EMB_B = (0.0, 1.0, 0.0)            # a different person (sim 0 vs A)


def topology():
    return CameraTopology(
        overlaps={("cam-4", "cam-7"), ("cam-1", "cam-2")},
        conveyor_links=[
            ConveyorLink("line-1", "P1", "P2", transit_min_sec=20.0, transit_max_sec=45.0)
        ],
    )


def coordinator(store=None):
    return Coordinator(
        settings=SwarmConfig(), topology=topology(), store=store or InMemoryEventStore()
    )


_seq = [0]


def ev(kind, subject, camera, track, at, **kw):
    _seq[0] += 1
    return SwarmEvent(
        event_id="evt-%04d" % _seq[0],
        site_id="site-1",
        camera_id=camera,
        agent_id=kw.pop("agent_id", "agent-a"),
        local_track_id=track,
        subject_kind=subject,
        kind=kind,
        observed_at=T0 + at,
        floor_position=kw.pop("pos", None),
        zone_id=kw.pop("zone_id", None),
        embedding=kw.pop("embedding", None),
        sku=kw.pop("sku", None),
        line_id=kw.pop("line_id", None),
        point_id=kw.pop("point_id", None),
    )


def sighting(camera, track, at, **kw):
    return ev("sighting", kw.pop("subject", "person"), camera, track, at, **kw)


def violation(camera, track, at, zone="no-smoking", **kw):
    return ev("violation", "person", camera, track, at, zone_id=zone, **kw)


def crossing(camera, track, at, point="P1", sku="beef-70", **kw):
    return ev("crossing", "carton", camera, track, at, point_id=point, sku=sku,
              line_id="line-1", **kw)


class PersonMergeTests(unittest.TestCase):
    def test_same_person_two_cameras_is_one_violation(self):
        coord = coordinator()
        coord.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        merged = coord.ingest(
            violation("cam-7", "p9", 1.0, pos=(10.8, 10.2), embedding=EMB_A_AGAIN)
        )
        self.assertIsNotNone(merged.merge_id)
        # The first camera's own report of the same episode joins by track.
        coord.ingest(violation("cam-4", "p1", 2.0, pos=(10.1, 10.0), embedding=EMB_A))
        counts = coord.counts()
        self.assertEqual(counts.persons, 1)
        self.assertEqual(counts.violations_by_zone, {"no-smoking": 1})
        record = coord.merges()[0]
        self.assertEqual(record.rule, "person_overlap")
        self.assertEqual(record.evidence["camera_pair"], ["cam-4", "cam-7"])
        self.assertAlmostEqual(record.evidence["floor_distance_m"], 0.82, places=2)
        self.assertGreater(record.evidence["embedding_similarity"], 0.99)

    def test_two_different_people_near_in_time_and_space_do_not_merge(self):
        coord = coordinator()
        coord.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        result = coord.ingest(
            violation("cam-7", "p2", 1.0, pos=(10.4, 10.1), embedding=EMB_B)
        )
        # Same place, same second — but the embeddings veto the merge.
        self.assertIsNone(result.merge_id)
        coord.ingest(violation("cam-4", "p1", 1.5, pos=(10.0, 10.0), embedding=EMB_A))
        counts = coord.counts()
        self.assertEqual(counts.persons, 2)
        self.assertEqual(counts.violations_by_zone, {"no-smoking": 2})

    def test_no_topology_relation_no_merge(self):
        coord = coordinator()
        coord.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        # cam-2 does not overlap cam-4: identical embedding, no merge.
        result = coord.ingest(
            sighting("cam-2", "p7", 1.0, pos=(10.1, 10.0), embedding=EMB_A_AGAIN)
        )
        self.assertIsNone(result.merge_id)
        self.assertEqual(coord.counts().persons, 2)

    def test_null_embedding_fallback_uses_tightened_gates(self):
        coord = coordinator()
        coord.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0)))
        merged = coord.ingest(violation("cam-7", "p9", 1.0, pos=(10.5, 10.0)))
        self.assertIsNotNone(merged.merge_id)
        record = coord.merges()[0]
        self.assertEqual(record.rule, "null_embedding_fallback")
        self.assertIsNone(record.evidence["embedding_similarity"])

        # 1.2 m apart is inside the person gate (1.5 m) but outside the
        # null-embedding gate (0.75 m): without appearance evidence the
        # coordinator must not merge.
        coord2 = coordinator()
        coord2.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0)))
        result = coord2.ingest(violation("cam-7", "p9", 1.0, pos=(11.2, 10.0)))
        self.assertIsNone(result.merge_id)
        self.assertEqual(coord2.counts().persons, 2)

    def test_ambiguous_match_merges_nothing(self):
        # X and Y never merge with each other (their embeddings disagree),
        # but the newcomer resembles both almost equally.
        emb_x = (1.0, 0.0, 0.0)
        emb_y = (0.3, 0.9539, 0.0)
        emb_z = (0.8, 0.587, 0.126)
        coord = coordinator()
        coord.ingest(sighting("cam-4", "px", 0.0, pos=(10.0, 10.0), embedding=emb_x))
        coord.ingest(sighting("cam-7", "py", 0.0, pos=(10.5, 10.0), embedding=emb_y))
        self.assertEqual(coord.counts().persons, 2)
        result = coord.ingest(
            sighting("cam-4", "pz", 1.0, pos=(10.25, 10.0), embedding=emb_z)
        )
        self.assertIsNone(result.merge_id)
        self.assertEqual(coord.counts().persons, 3)

    def test_vehicle_gate_pairing_merges_on_continuity(self):
        coord = coordinator()
        coord.ingest(sighting("cam-4", "v1", 0.0, subject="vehicle",
                              pos=(2.0, 3.0), embedding=EMB_A))
        merged = coord.ingest(sighting("cam-7", "v8", 2.0, subject="vehicle",
                                       pos=(2.9, 3.1), embedding=EMB_A_AGAIN))
        self.assertIsNotNone(merged.merge_id)
        self.assertEqual(coord.merges()[0].rule, "vehicle_continuity")
        self.assertEqual(coord.counts().vehicles, 1)


class EpisodeTests(unittest.TestCase):
    def test_episodes_split_after_the_gap_and_bridge_on_presence(self):
        coord = coordinator()
        coord.ingest(violation("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        coord.ingest(violation("cam-4", "p1", 100.0, pos=(10.0, 10.0), embedding=EMB_A))
        # Nothing in the zone for 100 s: two episodes, two violations.
        self.assertEqual(coord.counts().violations_by_zone, {"no-smoking": 2})

        coord2 = coordinator()
        coord2.ingest(violation("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        coord2.ingest(sighting("cam-4", "p1", 20.0, pos=(10.0, 10.0),
                               zone_id="no-smoking", embedding=EMB_A))
        coord2.ingest(sighting("cam-4", "p1", 45.0, pos=(10.0, 10.0),
                               zone_id="no-smoking", embedding=EMB_A))
        coord2.ingest(violation("cam-4", "p1", 70.0, pos=(10.0, 10.0), embedding=EMB_A))
        # Presence sightings bridge the gaps: one continuous episode.
        self.assertEqual(coord2.counts().violations_by_zone, {"no-smoking": 1})


class CartonMergeTests(unittest.TestCase):
    def test_same_carton_two_cameras_counts_once(self):
        coord = coordinator()
        coord.ingest(crossing("cam-1", "c1", 0.0))
        merged = coord.ingest(crossing("cam-2", "c9", 1.0))
        self.assertIsNotNone(merged.merge_id)
        self.assertEqual(coord.merges()[0].rule, "carton_same_point")
        counts = coord.counts()
        self.assertEqual(counts.cartons, 1)
        self.assertEqual(counts.cartons_by_point, {"P1": 1})

    def test_transit_links_one_carton_across_points(self):
        coord = coordinator()
        coord.ingest(crossing("cam-1", "c1", 0.0, point="P1"))
        merged = coord.ingest(crossing("cam-3", "c4", 30.0, point="P2"))
        self.assertIsNotNone(merged.merge_id)
        self.assertEqual(coord.merges()[0].rule, "carton_transit")
        counts = coord.counts()
        self.assertEqual(counts.cartons, 1)
        self.assertEqual(counts.cartons_by_point, {"P1": 1, "P2": 1})
        # A later P2 crossing outside every window is a different carton.
        coord.ingest(crossing("cam-3", "c8", 200.0, point="P2"))
        counts = coord.counts()
        self.assertEqual(counts.cartons, 2)
        self.assertEqual(counts.cartons_by_point, {"P1": 1, "P2": 2})

    def test_sku_mismatch_on_transit_alerts_and_never_merges(self):
        store = InMemoryEventStore()
        coord = coordinator(store)
        coord.ingest(crossing("cam-1", "c1", 0.0, point="P1", sku="beef-70"))
        result = coord.ingest(crossing("cam-3", "c4", 30.0, point="P2", sku="chicken-70"))
        self.assertIsNone(result.merge_id)
        self.assertIsNotNone(result.alert)
        self.assertIn("sku_mismatch", result.alert)
        self.assertEqual(coord.counts().cartons, 2)
        alerts = store.records("alerts")
        self.assertEqual(len(alerts), 1)
        self.assertEqual(alerts[0]["expected_sku"], "beef-70")
        self.assertEqual(alerts[0]["observed_sku"], "chicken-70")


class UnmergeTests(unittest.TestCase):
    def test_unmerge_restores_both_identities_and_counts(self):
        coord = coordinator()
        coord.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        merged = coord.ingest(
            violation("cam-7", "p9", 1.0, pos=(10.8, 10.2), embedding=EMB_A_AGAIN)
        )
        coord.ingest(violation("cam-4", "p1", 2.0, pos=(10.1, 10.0), embedding=EMB_A))
        self.assertEqual(coord.counts().persons, 1)
        self.assertEqual(coord.counts().violations_by_zone, {"no-smoking": 1})

        self.assertTrue(coord.unmerge(merged.merge_id))
        counts = coord.counts()
        self.assertEqual(counts.persons, 2)
        self.assertEqual(counts.violations_by_zone, {"no-smoking": 2})
        self.assertEqual(counts.active_merges, 0)
        # A second unmerge of the same record, and an unknown id, refuse.
        self.assertFalse(coord.unmerge(merged.merge_id))
        self.assertFalse(coord.unmerge("m-999999"))


class IdempotencyTests(unittest.TestCase):
    def test_replayed_events_change_nothing(self):
        coord = coordinator()
        first = sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A)
        second = violation("cam-7", "p9", 1.0, pos=(10.8, 10.2), embedding=EMB_A_AGAIN)
        coord.ingest(first)
        coord.ingest(second)
        before = coord.counts().to_dict()
        self.assertTrue(coord.ingest(first).duplicate)
        self.assertTrue(coord.ingest(second).duplicate)
        self.assertTrue(coord.ingest_dict(first.to_dict()).duplicate)
        self.assertEqual(coord.counts().to_dict(), before)


class FailoverTests(unittest.TestCase):
    def test_dead_agents_window_is_not_double_counted(self):
        store = InMemoryEventStore()
        coord = coordinator(store)
        coord.set_assignments({"cam-4": "agent-a", "cam-7": "agent-b"})
        first = sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0),
                         embedding=EMB_A, agent_id="agent-a")
        second = violation("cam-4", "p1", 1.0, pos=(10.0, 10.0),
                           embedding=EMB_A, agent_id="agent-a")
        coord.ingest(first)
        coord.ingest(second)
        before = coord.counts().to_dict()
        self.assertEqual(before["persons"], 1)
        self.assertEqual(before["violations_by_zone"], {"no-smoking": 1})

        # agent-a goes silent; agent-b keeps heartbeating.
        coord.record_heartbeat("agent-a", T0 - 100.0, ("cam-4",))
        coord.record_heartbeat("agent-b", T0 + 5.0, ("cam-7",))
        plan = coord.reassignment_plan(T0 + 6.0)
        self.assertEqual(plan.moves, {"cam-4": "agent-b"})
        self.assertEqual(plan.unassigned, [])
        coord.apply_reassignment(plan)
        self.assertEqual(coord.assignments()["cam-4"], "agent-b")

        # The replacement agent re-emits the dead agent's in-flight
        # events (same event ids) and then continues the same track:
        # nothing is counted twice.
        self.assertTrue(coord.ingest(first).duplicate)
        self.assertTrue(coord.ingest(second).duplicate)
        coord.ingest(sighting("cam-4", "p1", 3.0, pos=(10.0, 10.0),
                               embedding=EMB_A, agent_id="agent-b"))
        self.assertEqual(coord.counts().to_dict(), before)

    def test_liveness_is_deterministic_and_plans_least_loaded(self):
        coord = coordinator()
        coord.set_assignments({
            "cam-1": "dead-a", "cam-2": "dead-b",
            "cam-3": "live-a", "cam-4": "live-a",
        })
        coord.record_heartbeat("dead-a", T0 - 100.0, ("cam-1",))
        coord.record_heartbeat("live-a", T0 - 1.0, ("cam-3", "cam-4"))
        coord.record_heartbeat("live-b", T0 - 1.0, ())
        liveness = coord.agent_liveness(T0)
        self.assertFalse(liveness["dead-a"].alive)   # 100 s silent > 15 s
        self.assertTrue(liveness["live-a"].alive)
        self.assertTrue(liveness["live-b"].alive)
        self.assertNotIn("dead-b", liveness)         # never heartbeated
        plan = coord.reassignment_plan(T0)
        # live-b carries nothing, so both orphans land there (the second
        # still beats live-a's load of 2 after taking the first).
        self.assertEqual(plan.moves, {"cam-1": "live-b", "cam-2": "live-b"})
        self.assertEqual(plan.unassigned, [])

    def test_no_live_agent_leaves_cameras_unassigned(self):
        coord = coordinator()
        coord.set_assignments({"cam-1": "dead-a"})
        coord.record_heartbeat("dead-a", T0 - 100.0, ("cam-1",))
        plan = coord.reassignment_plan(T0)
        self.assertEqual(plan.moves, {})
        self.assertEqual(plan.unassigned, ["cam-1"])


class RestoreTests(unittest.TestCase):
    def test_restore_rebuilds_counts_and_reapplies_unmerges(self):
        store = InMemoryEventStore()
        coord = coordinator(store)
        coord.ingest(sighting("cam-4", "p1", 0.0, pos=(10.0, 10.0), embedding=EMB_A))
        merged = coord.ingest(
            violation("cam-7", "p9", 1.0, pos=(10.8, 10.2), embedding=EMB_A_AGAIN)
        )
        coord.ingest(crossing("cam-1", "c1", 0.0, point="P1"))
        coord.ingest(crossing("cam-3", "c4", 30.0, point="P2"))

        rebuilt = Coordinator.restore(SwarmConfig(), topology(), store)
        self.assertEqual(rebuilt.counts().to_dict(), coord.counts().to_dict())

        self.assertTrue(coord.unmerge(merged.merge_id))
        rebuilt_after = Coordinator.restore(SwarmConfig(), topology(), store)
        self.assertEqual(rebuilt_after.counts().to_dict(), coord.counts().to_dict())
        self.assertEqual(rebuilt_after.counts().persons, 2)


if __name__ == "__main__":
    unittest.main()
