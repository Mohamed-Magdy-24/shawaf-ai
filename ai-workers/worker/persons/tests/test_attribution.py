"""Violation attribution: snapshot face -> registry match -> record.

All embeddings are synthetic; the embedder is a stub port returning
canned candidates, which is exactly what the port exists for.
"""
import uuid
from datetime import datetime, timezone

import numpy as np

from worker.persons.attribution import PersonAttributor
from worker.persons.face_embedder import FaceCandidate, FaceEmbedder
from worker.persons.quality import FaceQuality
from worker.persons.registry import EnrolledPerson, PersonRegistry

SITE_PERSON = str(uuid.uuid4())
OTHER_PERSON = str(uuid.uuid4())
EVENT_ID = str(uuid.uuid4())
NOW = datetime(2026, 12, 9, 10, 0, tzinfo=timezone.utc)
QUALITY = FaceQuality(min_face_px=48, min_det_score=0.8, min_sharpness=40.0)


def _unit(*values):
    v = np.asarray(values, dtype=np.float32)
    return v / np.linalg.norm(v)


class StubEmbedder(FaceEmbedder):
    name = "stub"

    def __init__(self, candidates, available=True):
        self._candidates = candidates
        self._available = available
        self.calls = 0

    @property
    def available(self):
        return self._available

    def faces(self, image_bgr):
        self.calls += 1
        return list(self._candidates)


class RecordingPoster:
    def __init__(self, accept=True):
        self.records = []
        self.accept = accept

    def submit(self, record):
        if self.accept:
            self.records.append(record)
        return self.accept

    def flush(self):
        pass

    def stop(self):
        pass


def _registry():
    registry = PersonRegistry(match_threshold=0.35, match_margin=0.05)
    registry.replace_all(
        [
            EnrolledPerson(SITE_PERSON, "E-1", "First Person", (_unit(1.0, 0.0, 0.0),)),
            EnrolledPerson(OTHER_PERSON, "E-2", "Second Person", (_unit(0.0, 1.0, 0.0),)),
        ],
        version="1",
    )
    return registry


def _face(embedding, box=(120.0, 60.0, 200.0, 140.0), score=0.95, sharpness=120.0):
    return FaceCandidate(box=box, det_score=score, sharpness=sharpness, embedding=embedding)


def _attributor(embedder, poster=None, enabled=True, registry=None):
    return PersonAttributor(
        poster if poster is not None else RecordingPoster(),
        registry if registry is not None else _registry(),
        embedder,
        quality=QUALITY,
        enabled=enabled,
    )


# The violating person's box: the stub face at (120..200, 60..140) is inside it.
PERSON_BOX = (100.0, 40.0, 260.0, 320.0)
FRAME = np.zeros((360, 640, 3), dtype=np.uint8)


def test_matching_face_attributes_the_violation():
    poster = RecordingPoster()
    attributor = _attributor(StubEmbedder([_face(_unit(0.99, 0.1, 0.0))]), poster)
    record = attributor.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW)
    assert record is not None
    assert record.event_id == EVENT_ID
    assert record.person_id == SITE_PERSON
    assert record.business_id == "E-1"  # the wire identity (violations.person_id)
    assert record.person_match_confidence > 0.95
    assert record.match_source == "auto"
    assert poster.records == [record]


def test_detection_objects_are_accepted_as_boxes():
    class Det:
        x1, y1, x2, y2 = PERSON_BOX

    poster = RecordingPoster()
    attributor = _attributor(StubEmbedder([_face(_unit(1.0, 0.0, 0.0))]), poster)
    assert attributor.attribute_event(EVENT_ID, "cam-1", FRAME, [Det()], NOW) is not None


def test_disabled_attributor_never_touches_the_image():
    embedder = StubEmbedder([_face(_unit(1.0, 0.0, 0.0))])
    attributor = _attributor(embedder, enabled=False)
    assert attributor.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    assert embedder.calls == 0


def test_unavailable_embedder_and_empty_registry_attribute_nothing():
    poster = RecordingPoster()
    off = _attributor(StubEmbedder([_face(_unit(1.0, 0.0, 0.0))], available=False), poster)
    assert off.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    empty = _attributor(StubEmbedder([_face(_unit(1.0, 0.0, 0.0))]), poster, registry=PersonRegistry())
    assert empty.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    assert poster.records == []


def test_no_face_no_match_and_ambiguous_match_attribute_nothing():
    poster = RecordingPoster()
    no_face = _attributor(StubEmbedder([]), poster)
    assert no_face.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    stranger = _attributor(StubEmbedder([_face(_unit(0.0, 0.0, 1.0))]), poster)
    assert stranger.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    ambiguous = _attributor(StubEmbedder([_face(_unit(1.0, 1.0, 0.0))]), poster)
    assert ambiguous.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    assert poster.records == []


def test_a_bystanders_face_does_not_inherit_the_violation():
    # The only face is far outside the violating person's box.
    bystander = _face(_unit(1.0, 0.0, 0.0), box=(420.0, 60.0, 500.0, 140.0))
    poster = RecordingPoster()
    attributor = _attributor(StubEmbedder([bystander]), poster)
    assert attributor.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    assert poster.records == []


def test_a_blurry_face_is_not_matched():
    blurry = _face(_unit(1.0, 0.0, 0.0), sharpness=5.0)
    poster = RecordingPoster()
    attributor = _attributor(StubEmbedder([blurry]), poster)
    assert attributor.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    assert poster.records == []


def test_poster_refusal_and_garbage_input_never_raise():
    refusing = _attributor(
        StubEmbedder([_face(_unit(1.0, 0.0, 0.0))]), RecordingPoster(accept=False)
    )
    assert refusing.attribute_event(EVENT_ID, "cam-1", FRAME, [PERSON_BOX], NOW) is None
    attributor = _attributor(StubEmbedder([_face(_unit(1.0, 0.0, 0.0))]))
    assert attributor.attribute_event(EVENT_ID, "cam-1", None, [PERSON_BOX], NOW) is None
    assert attributor.attribute_event(EVENT_ID, "cam-1", FRAME, [], NOW) is None
    assert attributor.attribute_event(EVENT_ID, "cam-1", FRAME, ["junk"], NOW) is None
