"""The swarm event envelope: strict validation, lossless round-trip.

The envelope is the contract between stateless edge agents and the
coordinator, so the tests pin both directions: a well-formed dict parses
and re-serialises to itself, and every malformed shape the store could
be handed is refused (fail off, never half-accepted).
"""
import unittest

from worker.swarm.events import (
    embedding_similarity,
    event_from_dict,
    floor_distance,
)


def envelope(**overrides):
    data = {
        "schema_version": 1,
        "event_id": "evt-0001",
        "site_id": "site-1",
        "camera_id": "cam-4",
        "agent_id": "agent-a",
        "local_track_id": "trk-9",
        "subject_kind": "person",
        "kind": "sighting",
        "observed_at": 1700000000.0,
        "floor_position": [10.0, 4.5],
        "zone_id": None,
        "embedding_ref": "emb/trk-9",
        "embedding": [1.0, 0.0, 0.0],
        "sku": None,
        "line_id": None,
        "point_id": None,
        "evidence_ref": "frames/evt-0001.jpg",
        "model_version": "factory-v7",
    }
    data.update(overrides)
    return data


class EventParsingTests(unittest.TestCase):
    def test_round_trip_is_lossless(self):
        event = event_from_dict(envelope())
        self.assertIsNotNone(event)
        self.assertEqual(event_from_dict(event.to_dict()), event)
        self.assertEqual(event.floor_position, (10.0, 4.5))
        self.assertEqual(event.embedding, (1.0, 0.0, 0.0))

    def test_unknown_keys_are_ignored_within_a_version(self):
        event = event_from_dict(envelope(future_field={"x": 1}))
        self.assertIsNotNone(event)

    def test_wrong_schema_version_refused(self):
        self.assertIsNone(event_from_dict(envelope(schema_version=2)))
        self.assertIsNone(event_from_dict(envelope(schema_version=None)))

    def test_missing_or_unsafe_ids_refused(self):
        self.assertIsNone(event_from_dict(envelope(event_id="")))
        self.assertIsNone(event_from_dict(envelope(event_id="../escape")))
        self.assertIsNone(event_from_dict(envelope(camera_id=None)))
        self.assertIsNone(event_from_dict(envelope(local_track_id=7)))

    def test_kind_subject_combinations(self):
        self.assertIsNone(event_from_dict(envelope(kind="violation", subject_kind="carton", zone_id="z")))
        self.assertIsNone(event_from_dict(envelope(kind="crossing", subject_kind="person", point_id="P1")))
        self.assertIsNotNone(event_from_dict(envelope(kind="violation", zone_id="gate")))
        self.assertIsNotNone(event_from_dict(envelope(kind="crossing", subject_kind="carton", point_id="P1")))

    def test_kind_required_fields(self):
        # A crossing names its count point; a violation names its zone.
        self.assertIsNone(event_from_dict(envelope(kind="crossing", subject_kind="carton")))
        self.assertIsNone(event_from_dict(envelope(kind="violation")))

    def test_bad_times_and_positions_refused(self):
        self.assertIsNone(event_from_dict(envelope(observed_at=-5.0)))
        self.assertIsNone(event_from_dict(envelope(observed_at="now")))
        self.assertIsNone(event_from_dict(envelope(floor_position=[1.0])))
        self.assertIsNone(event_from_dict(envelope(floor_position=[1.0, "y"])))
        self.assertIsNone(event_from_dict(envelope(floor_position="10,4")))

    def test_bad_embeddings_refused(self):
        self.assertIsNone(event_from_dict(envelope(embedding=[])))
        self.assertIsNone(event_from_dict(envelope(embedding=[1.0, float("nan")])))
        self.assertIsNone(event_from_dict(envelope(embedding="abc")))

    def test_non_dict_refused(self):
        self.assertIsNone(event_from_dict(None))
        self.assertIsNone(event_from_dict(["not", "a", "dict"]))


class SimilarityTests(unittest.TestCase):
    def test_identical_and_orthogonal(self):
        self.assertAlmostEqual(embedding_similarity((1.0, 0.0), (1.0, 0.0)), 1.0)
        self.assertAlmostEqual(embedding_similarity((1.0, 0.0), (0.0, 1.0)), 0.0)

    def test_unnormalised_vectors_are_handled(self):
        self.assertAlmostEqual(embedding_similarity((2.0, 0.0), (5.0, 0.0)), 1.0)

    def test_absent_or_unusable_is_none_not_zero(self):
        self.assertIsNone(embedding_similarity(None, (1.0, 0.0)))
        self.assertIsNone(embedding_similarity((1.0, 0.0), None))
        self.assertIsNone(embedding_similarity((0.0, 0.0), (1.0, 0.0)))
        self.assertIsNone(embedding_similarity((1.0, 0.0), (1.0, 0.0, 0.0)))

    def test_floor_distance(self):
        self.assertAlmostEqual(floor_distance((0.0, 0.0), (3.0, 4.0)), 5.0)
        self.assertIsNone(floor_distance(None, (3.0, 4.0)))
        self.assertIsNone(floor_distance((0.0, 0.0), None))


if __name__ == "__main__":
    unittest.main()
