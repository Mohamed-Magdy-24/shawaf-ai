"""Role-rule enforce mode (ROLE_BASED_RULES s.3.2-s.3.6, slice 3).

Enforce emits what shadow counted: role violations with the s.3.4
snapshot, unknown alerts to the resolution queue, management
suppression, episode + cross-camera dedup, mode transitions, and
the PPE candidate association source. Shadow/off emit nothing.
"""
import uuid
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import numpy as np

from worker.factory_rules import ppe_candidates, ppe_candidates_from_detections
from worker.persons.face_embedder import FaceCandidate
from worker.persons.registry import EnrolledPerson, PersonRegistry, VisitEntry
from worker.persons.role_engine import (
    RoleRuleEngine,
    RoleViolationPoster,
    build_role_violation_payload,
    build_unknown_alert_payload,
    validate_role_violation_payload,
    validate_unknown_alert_payload,
)
from worker.persons.roles import PpeObservation, parse_role_rules

WORKER = "role-worker"
MANAGEMENT = "role-management"
VISITOR = "role-visitor"
NOW = datetime(2026, 12, 11, 10, 0, tzinfo=timezone.utc)
FRAME = np.zeros((240, 320, 3), dtype=np.uint8)


def _unit(*values):
    v = np.asarray(values, dtype=np.float32)
    return v / np.linalg.norm(v)


def _role_doc(mode="enforce"):
    return parse_role_rules({
        "mode": mode,
        "roles": [
            {"id": WORKER, "name": "Worker", "is_system": True,
             "default_access": "denied", "default_mask_required": True,
             "default_hairnet_required": True},
            {"id": MANAGEMENT, "name": "Management", "is_system": True,
             "default_access": "allowed", "default_mask_required": False,
             "default_hairnet_required": False},
            {"id": VISITOR, "name": "Visitor", "default_access": "denied",
             "default_mask_required": True, "default_hairnet_required": True},
        ],
        "rules": [
            {"role_id": WORKER, "zone_type": "ppe_required", "access": "allowed"},
            {"role_id": WORKER, "zone_type": "pedestrian_walkway", "access": "allowed"},
            {"role_id": WORKER, "zone_id": "zone-wh-1",
             "hairnet_required": True, "mask_required": False},
            {"role_id": VISITOR, "zone_type": "pedestrian_walkway", "access": "allowed"},
        ],
    }, version="v7")


def _registry(mode="enforce", visits=()):
    registry = PersonRegistry(match_threshold=0.35, match_margin=0.05)
    registry.replace_all(
        [
            EnrolledPerson(str(uuid.uuid4()), "E-1", "Worker One",
                           (_unit(1, 0, 0),), role_id=WORKER),
            EnrolledPerson(str(uuid.uuid4()), "E-2", "Boss",
                           (_unit(0, 1, 0),), role_id=MANAGEMENT),
        ],
        version="v7",
        visits=visits,
        role_document=_role_doc(mode),
    )
    return registry


class FakeEmbedder:
    available = True

    def __init__(self, queue):
        self.queue = list(queue)
        self.calls = 0

    def faces(self, image_bgr):
        self.calls += 1
        embedding = self.queue.pop(0) if self.queue else None
        if embedding is None:
            return []
        return [FaceCandidate(
            box=(20.0, 20.0, 80.0, 90.0), det_score=0.95,
            sharpness=100.0, embedding=embedding,
        )]


class RecordingPoster:
    def __init__(self):
        self.records = []

    def submit(self, record):
        self.records.append(record)
        return True


def _person(track_id=1, label="person"):
    return SimpleNamespace(
        x1=0.0, y1=0.0, x2=100.0, y2=200.0,
        label=label, track_id=track_id, confidence=0.92,
    )


def _engine(embedder, mode="enforce", registry=None, **kwargs):
    kwargs.setdefault("alert_poster", RecordingPoster())
    kwargs.setdefault("violation_poster", RecordingPoster())
    return RoleRuleEngine(
        registry or _registry(mode), embedder, enabled=True, **kwargs)


def _enter(engine, camera="cam-1", track=1, zone="zone-r",
           name="Restricted", ztype="restricted_entry", mono=100.0):
    return engine.observe_entry(
        camera, _person(track), zone, name, ztype, FRAME, NOW, now_mono=mono)


# -- violation emission -------------------------------------------------------


def test_worker_denied_zone_emits_snapshot_violation_once():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]))
    _enter(engine)
    posted = engine._violation_poster.records
    assert len(posted) == 1
    record = posted[0]
    assert record.rule_code == "zone_access_denied"
    assert record.role_id == WORKER and record.role_name == "Worker"
    assert record.person_business_id == "E-1"
    assert record.rules_version == "v7"
    assert record.zone_id == "zone-r"
    payload = build_role_violation_payload(record, "site-1")
    assert validate_role_violation_payload(payload) is None
    assert payload["identity_status"] == "identified"
    assert payload["severity"] == "CRITICAL"
    # Re-entry inside the episode gap: no second accusation.
    engine.observe_exit("cam-1", 1, "zone-r", now_mono=110.0)
    _enter(engine, mono=120.0)
    assert len(engine._violation_poster.records) == 1
    assert engine.counters.snapshot() == []  # enforce is not shadow


def test_management_denied_zone_emits_nothing():
    engine = _engine(FakeEmbedder([_unit(0, 1, 0)]))
    _enter(engine)
    assert engine._violation_poster.records == []
    assert engine._alert_poster.records == []


def test_worker_allowed_zone_emits_nothing():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]))
    _enter(engine, zone="zone-line", name="Line", ztype="ppe_required")
    assert engine._violation_poster.records == []


def test_cross_camera_same_person_same_zone_one_violation():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0), _unit(1, 0, 0)]))
    _enter(engine, camera="cam-1", track=1, mono=100.0)
    _enter(engine, camera="cam-2", track=9, mono=105.0)
    assert len(engine._violation_poster.records) == 1


def test_access_and_ppe_both_fire_distinct_codes():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]), ppe_confirm_samples=1)
    _enter(engine, zone="zone-line", name="Line", ztype="ppe_required")
    # Worker is allowed on the line; PPE candidate there violates.
    engine.observe_ppe_candidate(
        "cam-1", _person(), "zone-line", "Line", "ppe_required",
        PpeObservation(missing_mask=True, missing_hairnet=True),
        FRAME, NOW, now_mono=101.0)
    codes = [r.rule_code for r in engine._violation_poster.records]
    assert codes == ["ppe_mask_missing", "ppe_hairnet_missing"]


def test_ppe_confirmation_vote_gates_accusation():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]))  # confirm = 3
    for step in range(2):
        engine.observe_ppe_candidate(
            "cam-1", _person(), "zone-wh-1", "Warehouse",
            "pedestrian_walkway",
            PpeObservation(missing_hairnet=True),
            FRAME, NOW, now_mono=100.0 + step)
    assert engine._violation_poster.records == []
    engine.observe_ppe_candidate(
        "cam-1", _person(), "zone-wh-1", "Warehouse", "pedestrian_walkway",
        PpeObservation(missing_hairnet=True), FRAME, NOW, now_mono=102.0)
    codes = [r.rule_code for r in engine._violation_poster.records]
    assert codes == ["ppe_hairnet_missing"]


def test_management_ppe_suppressed_in_enforce():
    engine = _engine(FakeEmbedder([_unit(0, 1, 0)]), ppe_confirm_samples=1)
    engine.observe_ppe_candidate(
        "cam-1", _person(), "zone-line", "Line", "ppe_required",
        PpeObservation(missing_mask=True, missing_hairnet=True),
        FRAME, NOW, now_mono=100.0)
    assert engine._violation_poster.records == []


def test_visitor_violation_carries_visit_id():
    visit_id = str(uuid.uuid4())
    visit = VisitEntry(
        visit_id=visit_id, visitor_name="Guest", role_id=VISITOR,
        allowed_zone_ids=(), valid_from=NOW - timedelta(hours=1),
        expires_at=NOW + timedelta(hours=4),
        embeddings=(_unit(0, 0, 1),),
    )
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]),
                     registry=_registry(visits=(visit,)))
    _enter(engine)  # visitor in restricted zone: denied by matrix
    posted = engine._violation_poster.records
    assert len(posted) == 1
    assert posted[0].visit_id == visit_id
    assert posted[0].person_business_id == ""
    assert engine._alert_poster.records == []  # recognised, not unknown


def test_evidence_saver_fills_snapshot_and_clip():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]))
    saved = []

    def saver(name, frame, detection, now_mono):
        saved.append(name)
        return ("site/2026/evidence.jpg", "site/2026/evidence.mp4")

    engine.register_evidence_saver("cam-1", saver)
    _enter(engine)
    record = engine._violation_poster.records[0]
    assert record.snapshot_path == "site/2026/evidence.jpg"
    assert record.clip_path == "site/2026/evidence.mp4"
    assert saved == [record.event_id]


# -- unknown alerts -------------------------------------------------------------


def test_unknown_enforce_posts_alert_with_embedding_no_violation():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]))
    _enter(engine, zone="zone-line", name="Line", ztype="ppe_required")
    assert engine._violation_poster.records == []
    posted = engine._alert_poster.records
    assert len(posted) == 1
    assert posted[0].severity == "elevated"
    assert posted[0].identity_status == "not_enrolled"
    assert posted[0].face_embedding is not None
    payload = build_unknown_alert_payload(posted[0], "site-1")
    assert validate_unknown_alert_payload(payload) is None
    assert payload["face_embedding"]


def test_unknown_critical_restricted_and_final_upsert_on_exit():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]))
    _enter(engine)
    engine.observe_people("cam-1", [_person()], FRAME, NOW, now_mono=105.0)
    engine.observe_exit("cam-1", 1, "zone-r", now_mono=110.0)
    posted = engine._alert_poster.records
    assert len(posted) == 2  # first post + final upsert, same key
    assert posted[0].episode_key == posted[1].episode_key
    assert posted[0].severity == "critical"
    assert posted[1].sighting_count >= 2


def test_unknown_cross_camera_same_face_one_alert_key():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1), _unit(0, 0, 1)]))
    _enter(engine, camera="cam-1", track=1, mono=100.0)
    _enter(engine, camera="cam-2", track=7, mono=110.0)
    keys = {r.episode_key for r in engine._alert_poster.records}
    assert len(keys) == 1


def test_not_identifiable_routine_never_queues_even_in_enforce():
    engine = _engine(FakeEmbedder([None]), max_identify_attempts=1)
    _enter(engine, zone="zone-walk", name="Walkway",
           ztype="pedestrian_walkway")
    assert engine._alert_poster.records == []
    counts = {(c["kind"], c["severity"]) for c in engine.counters.snapshot()}
    assert ("unknown_counter_only", "routine") in counts


def test_not_identifiable_elevated_alerts_and_merges():
    engine = _engine(FakeEmbedder([None, None]), max_identify_attempts=1)
    _enter(engine, track=1, zone="zone-line", name="Line",
           ztype="ppe_required", mono=100.0)
    _enter(engine, track=2, zone="zone-line", name="Line",
           ztype="ppe_required", mono=200.0)
    keys = {r.episode_key for r in engine._alert_poster.records}
    assert len(keys) == 1  # merge window: one queue item
    assert engine._alert_poster.records[0].identity_status == "not_identifiable"


def test_identified_later_cancels_posted_alert_then_evaluates():
    engine = _engine(FakeEmbedder([None, _unit(1, 0, 0)]))
    _enter(engine)  # critical zone, no face: alert posts
    assert len(engine._alert_poster.records) == 1
    engine.observe_people("cam-1", [_person()], FRAME, NOW, now_mono=105.0)
    alerts = engine._alert_poster.records
    assert len(alerts) == 2
    assert alerts[1].identified_later is True
    assert alerts[1].episode_key == alerts[0].episode_key
    # Now identified as the worker in a denied zone: violation emits.
    codes = [r.rule_code for r in engine._violation_poster.records]
    assert codes == ["zone_access_denied"]


def test_unknown_ppe_context_on_alert_never_violation():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]), ppe_confirm_samples=1)
    engine.observe_ppe_candidate(
        "cam-1", _person(), "zone-line", "Line", "ppe_required",
        PpeObservation(missing_hairnet=True), FRAME, NOW, now_mono=100.0)
    assert engine._violation_poster.records == []
    posted = engine._alert_poster.records
    assert len(posted) == 1
    assert posted[0].missing_hairnet is True


# -- modes ----------------------------------------------------------------------


def test_shadow_emits_nothing_enforce_transition_emits():
    registry = _registry(mode="shadow")
    engine = _engine(FakeEmbedder([_unit(1, 0, 0), _unit(1, 0, 0)]),
                     registry=registry)
    assert not engine.enforcing
    _enter(engine, mono=100.0)
    assert engine._violation_poster.records == []
    assert engine.counters.snapshot()  # would-be counted
    # Relay sync flips the site to enforce: next episode emits.
    registry.replace_all(
        [EnrolledPerson(str(uuid.uuid4()), "E-1", "Worker One",
                        (_unit(1, 0, 0),), role_id=WORKER)],
        version="v8", role_document=_role_doc("enforce"))
    assert engine.enforcing
    _enter(engine, track=2, mono=200.0)
    assert len(engine._violation_poster.records) == 1


def test_enforce_to_off_stops_emission():
    registry = _registry(mode="enforce")
    engine = _engine(FakeEmbedder([_unit(1, 0, 0), _unit(1, 0, 0)]),
                     registry=registry)
    _enter(engine, mono=100.0)
    assert len(engine._violation_poster.records) == 1
    registry.replace_all(
        [EnrolledPerson(str(uuid.uuid4()), "E-1", "Worker One",
                        (_unit(1, 0, 0),), role_id=WORKER)],
        version="v9", role_document=_role_doc("off"))
    assert not engine.enforcing
    _enter(engine, track=2, mono=200.0)
    assert len(engine._violation_poster.records) == 1


def test_flag_off_enforce_document_is_inert():
    embedder = FakeEmbedder([_unit(1, 0, 0)])
    engine = RoleRuleEngine(
        _registry("enforce"), embedder, enabled=False,
        alert_poster=RecordingPoster(), violation_poster=RecordingPoster())
    assert not engine.enforcing
    _enter(engine)
    assert embedder.calls == 0
    assert engine._violation_poster.records == []


def test_violation_poster_wire_contract():
    poster = RoleViolationPoster("", "", "site-1", autostart=False)
    assert poster.path == "/api/v1/edge/events"
    payload = {
        "event_id": "e1", "site_id": "site-1", "rule_code": "nope",
        "severity": "WARNING", "confidence": 0.9,
        "person_match_confidence": 0.9,
    }
    assert validate_role_violation_payload(payload)


# -- PPE candidate association source --------------------------------------------


def test_factory_boxes_attach_to_smallest_owning_person():
    near = _person(1)  # 100x200
    far = SimpleNamespace(x1=0.0, y1=0.0, x2=400.0, y2=400.0,
                          label="person", track_id=2, confidence=0.9)
    dets = [
        {"label": "no_head_cover", "box": [40, 10, 20, 20], "score": 0.9},
        {"label": "no_face_mask", "box": [40, 30, 20, 20], "score": 0.9},
        {"label": "no_head_cover", "box": [900, 900, 20, 20], "score": 0.9},
        {"label": "cigarette", "box": [40, 10, 5, 5], "score": 0.9},
    ]
    candidates = ppe_candidates(dets, [far, near])
    assert len(candidates) == 1
    person, missing = candidates[0]
    assert person.track_id == 1
    assert missing == {"hairnet": True, "mask": True}


def test_factory_box_below_head_region_does_not_attach():
    dets = [{"label": "no_head_cover", "box": [40, 180, 20, 20],
             "score": 0.9}]
    assert ppe_candidates(dets, [_person(1)]) == []


def test_main_detector_person_classes_are_candidates():
    dets = [
        _person(1, label="person_no_mask"),
        _person(1, label="person_no_hairnet"),
        _person(2, label="person"),
        _person(-1, label="person_no_mask"),
    ]
    candidates = ppe_candidates_from_detections(dets)
    assert len(candidates) == 1
    assert candidates[0][1] == {"mask": True, "hairnet": True}
