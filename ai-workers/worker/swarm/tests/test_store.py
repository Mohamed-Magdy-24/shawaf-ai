"""The shared store: append-only semantics on both adapters.

The folder adapter is the design's edge store, so its tests pin the
properties the coordinator's failover story rests on: an event id lands
exactly once however many agents append it, records keep append order,
and a fresh store object over the same folder sees everything.
"""
import tempfile
import unittest
from pathlib import Path

from worker.swarm.events import SwarmEvent
from worker.swarm.store import FolderEventStore, InMemoryEventStore

T0 = 1700000000.0


def make_event(event_id="evt-0001", camera="cam-4"):
    return SwarmEvent(
        event_id=event_id, site_id="site-1", camera_id=camera,
        agent_id="agent-a", local_track_id="trk-1", subject_kind="person",
        kind="sighting", observed_at=T0, floor_position=(1.0, 2.0),
        embedding=(1.0, 0.0),
    )


class InMemoryStoreTests(unittest.TestCase):
    def test_duplicate_event_id_reports_false(self):
        store = InMemoryEventStore()
        self.assertTrue(store.append_event(make_event()))
        self.assertFalse(store.append_event(make_event()))
        self.assertTrue(store.has_event("evt-0001"))
        self.assertEqual(len(store.events()), 1)

    def test_records_keep_append_order(self):
        store = InMemoryEventStore()
        store.append_record("merges", {"merge_id": "m-1"})
        store.append_record("merges", {"merge_id": "m-2"})
        self.assertEqual(
            [r["merge_id"] for r in store.records("merges")], ["m-1", "m-2"]
        )

    def test_latest_heartbeat_wins(self):
        store = InMemoryEventStore()
        store.record_heartbeat("agent-a", T0 + 10.0, ("cam-4",))
        store.record_heartbeat("agent-a", T0 + 5.0, ("cam-9",))
        at, cameras = store.heartbeats()["agent-a"]
        self.assertEqual(at, T0 + 10.0)
        self.assertEqual(cameras, ("cam-4",))


class FolderStoreTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name) / "swarm-store"

    def tearDown(self):
        self._tmp.cleanup()

    def test_events_round_trip_and_never_overwrite(self):
        store = FolderEventStore(str(self.root))
        event = make_event()
        self.assertTrue(store.append_event(event))
        self.assertFalse(store.append_event(event))
        self.assertTrue((self.root / "events" / "evt-0001.json").exists())
        reopened = FolderEventStore(str(self.root))
        self.assertEqual(reopened.events(), [event])
        self.assertTrue(reopened.has_event("evt-0001"))

    def test_records_and_assignments_survive_reopen(self):
        store = FolderEventStore(str(self.root))
        store.append_record("merges", {"merge_id": "m-000001", "rule": "person_overlap"})
        store.append_record("unmerges", {"merge_id": "m-000001"})
        store.set_assignments({"cam-4": "agent-b"})
        reopened = FolderEventStore(str(self.root))
        self.assertEqual(reopened.records("merges")[0]["merge_id"], "m-000001")
        self.assertEqual(reopened.records("unmerges")[0]["merge_id"], "m-000001")
        self.assertEqual(reopened.assignments(), {"cam-4": "agent-b"})

    def test_heartbeats_latest_per_agent(self):
        store = FolderEventStore(str(self.root))
        store.record_heartbeat("agent-a", T0, ("cam-4",))
        store.record_heartbeat("agent-a", T0 + 5.0, ("cam-4", "cam-7"))
        store.record_heartbeat("agent-b", T0 + 1.0, ("cam-9",))
        heartbeats = FolderEventStore(str(self.root)).heartbeats()
        self.assertEqual(heartbeats["agent-a"], (T0 + 5.0, ("cam-4", "cam-7")))
        self.assertEqual(heartbeats["agent-b"], (T0 + 1.0, ("cam-9",)))

    def test_corrupt_event_file_is_skipped_not_fatal(self):
        store = FolderEventStore(str(self.root))
        store.append_event(make_event())
        (self.root / "events" / "evt-broken.json").write_text("{not json")
        events = FolderEventStore(str(self.root)).events()
        self.assertEqual([e.event_id for e in events], ["evt-0001"])


if __name__ == "__main__":
    unittest.main()
