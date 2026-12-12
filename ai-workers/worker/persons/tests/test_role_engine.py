"""Role-rule shadow runtime: identify-on-candidate, unknown alerts,
anti-spam, counters (ROLE_BASED_RULES s.3.2/s.3.5/s.3.6, slice 2)."""
import base64
import uuid
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import numpy as np

from worker.persons.face_embedder import FaceCandidate
from worker.persons.registry import (
    EnrolledPerson,
    PersonRegistry,
    parse_registry_document_full,
)
from worker.persons.role_engine import (
    RoleRuleEngine,
    ShadowCounters,
    UnknownAlertPoster,
    build_unknown_alert_payload,
    validate_unknown_alert_payload,
)
from worker.persons.roles import PpeObservation, parse_role_rules

WORKER = "role-worker"
MANAGEMENT = "role-management"
VISITOR = "role-visitor"
NOW = datetime(2026, 12, 10, 10, 0, tzinfo=timezone.utc)
FRAME = np.zeros((240, 320, 3), dtype=np.uint8)


def _unit(*values):
    v = np.asarray(values, dtype=np.float32)
    return v / np.linalg.norm(v)


def _wire(vec):
    return base64.b64encode(vec.astype("<f4").tobytes()).decode()


def _role_doc(mode="shadow"):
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
        ],
    }, version="v1")


def _registry(mode="shadow", visits=()):
    registry = PersonRegistry(match_threshold=0.35, match_margin=0.05)
    registry.replace_all(
        [
            EnrolledPerson(str(uuid.uuid4()), "E-1", "Worker One",
                           (_unit(1, 0, 0),), role_id=WORKER),
            EnrolledPerson(str(uuid.uuid4()), "E-2", "Boss",
                           (_unit(0, 1, 0),), role_id=MANAGEMENT),
        ],
        version="v1",
        visits=visits,
        role_document=_role_doc(mode),
    )
    return registry


class FakeEmbedder:
    """Returns queued face embeddings (None entry = no usable face)."""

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


def _person(track_id=1):
    return SimpleNamespace(
        x1=0.0, y1=0.0, x2=100.0, y2=200.0,
        label="person", track_id=track_id,
    )


def _engine(embedder, mode="shadow", registry=None, **kwargs):
    return RoleRuleEngine(
        registry or _registry(mode), embedder, enabled=True, **kwargs
    )


def _counts(engine):
    return {(c["kind"], c["rule_code"], c["severity"], c["identity_status"]): c["count"]
            for c in engine.counters.snapshot()}


def test_worker_in_restricted_zone_would_violate_once_per_episode():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]))
    ev = engine.observe_entry("cam-1", _person(), "zone-r", "Restricted",
                              "restricted_entry", FRAME, NOW, now_mono=100.0)
    assert ev.rule_codes == ("zone_access_denied",)
    # Re-entry within the episode gap: same episode, no double count,
    # and no second identification (identity cached on the track).
    engine.observe_exit("cam-1", 1, "zone-r", now_mono=110.0)
    engine.observe_entry("cam-1", _person(), "zone-r", "Restricted",
                         "restricted_entry", FRAME, NOW, now_mono=120.0)
    assert _counts(engine)[("would_be_violation", "zone_access_denied", "", "identified")] == 1
    assert engine._embedder.calls == 1


def test_management_in_restricted_zone_is_suppression_not_violation():
    engine = _engine(FakeEmbedder([_unit(0, 1, 0)]))
    ev = engine.observe_entry("cam-1", _person(), "zone-r", "Restricted",
                              "restricted_entry", FRAME, NOW, now_mono=100.0)
    assert ev.rule_codes == ()
    counts = _counts(engine)
    assert counts[("suppression", "", "", "identified")] == 1
    assert not any(k[0] == "would_be_violation" for k in counts)


def test_unknown_not_enrolled_alerts_never_violates():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]))  # clear face, no match
    ev = engine.observe_entry("cam-1", _person(), "zone-line", "Line 1",
                              "ppe_required", FRAME, NOW, now_mono=100.0)
    assert ev is None
    counts = _counts(engine)
    assert counts[("unknown_alert", "", "elevated", "not_enrolled")] == 1
    assert not any(k[0] == "would_be_violation" for k in counts)


def test_unknown_in_restricted_zone_is_critical():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]))
    engine.observe_entry("cam-1", _person(), "zone-r", "Restricted",
                         "restricted_entry", FRAME, NOW, now_mono=100.0)
    assert _counts(engine)[("unknown_alert", "", "critical", "not_enrolled")] == 1


def test_not_identifiable_routine_is_counter_only():
    engine = _engine(FakeEmbedder([None]), max_identify_attempts=1)
    engine.observe_entry("cam-1", _person(), "zone-walk", "Walkway",
                         "pedestrian_walkway", FRAME, NOW, now_mono=100.0)
    counts = _counts(engine)
    assert counts[("unknown_counter_only", "", "routine", "not_identifiable")] == 1
    assert not any(k[0] == "unknown_alert" for k in counts)


def test_not_identifiable_retries_then_identifies():
    embedder = FakeEmbedder([None, _unit(1, 0, 0)])
    engine = _engine(embedder)
    engine.observe_entry("cam-1", _person(), "zone-r", "Restricted",
                         "restricted_entry", FRAME, NOW, now_mono=100.0)
    # Critical zone: would-be alert counted on the first attempt.
    assert _counts(engine)[("unknown_alert", "", "critical", "not_identifiable")] == 1
    # He turns toward the camera: identified on retry, evaluated.
    engine.observe_people("cam-1", [_person()], FRAME, NOW, now_mono=105.0)
    assert _counts(engine)[("would_be_violation", "zone_access_denied", "", "identified")] == 1


def test_not_identifiable_merge_window():
    engine = _engine(FakeEmbedder([None, None]), max_identify_attempts=1)
    engine.observe_entry("cam-1", _person(1), "zone-line", "Line 1",
                         "ppe_required", FRAME, NOW, now_mono=100.0)
    engine.observe_entry("cam-1", _person(2), "zone-line", "Line 1",
                         "ppe_required", FRAME, NOW, now_mono=200.0)
    counts = _counts(engine)
    assert counts[("unknown_alert", "", "elevated", "not_identifiable")] == 1
    assert counts[("unknown_alert_merged", "", "elevated", "not_identifiable")] == 1


def test_ppe_candidate_worker_warehouse_hairnet():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]))
    # Confirmation vote (slice 3): a missing dimension accuses only
    # after ROLE_PPE_CONFIRM_SAMPLES consecutive candidate samples.
    ev = None
    for step in range(3):
        ev = engine.observe_ppe_candidate(
            "cam-1", _person(), "zone-wh-1", "Warehouse", "pedestrian_walkway",
            PpeObservation(missing_mask=True, missing_hairnet=True),
            FRAME, NOW, now_mono=100.0 + step,
        )
    assert ev.rule_codes == ("ppe_hairnet_missing",)


def test_ppe_candidate_unknown_attaches_context_not_violation():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]))
    ev = engine.observe_ppe_candidate(
        "cam-1", _person(), "zone-line", "Line 1", "ppe_required",
        PpeObservation(missing_hairnet=True), FRAME, NOW, now_mono=100.0,
    )
    assert ev is None
    counts = _counts(engine)
    assert counts[("unknown_alert", "", "elevated", "not_enrolled")] == 1
    assert not any(k[0] == "would_be_violation" for k in counts)


def test_mode_off_and_flag_off_are_inert():
    embedder = FakeEmbedder([_unit(1, 0, 0)])
    engine = _engine(embedder, mode="off")
    assert engine.observe_entry("cam-1", _person(), "zone-r", "R",
                                "restricted_entry", FRAME, NOW, now_mono=1.0) is None
    assert embedder.calls == 0
    assert engine.counters.snapshot() == []

    disabled = RoleRuleEngine(_registry(), embedder, enabled=False)
    assert disabled.observe_entry("cam-1", _person(), "zone-r", "R",
                                  "restricted_entry", FRAME, NOW, now_mono=1.0) is None
    assert embedder.calls == 0


def test_enforce_mode_posts_unknown_alert_not_counter():
    # Slice 3 flips slice 2's shadowed enforce: the alert posts to
    # the queue and no shadow counter is recorded for it.
    posted = []

    class RecordingPoster:
        def submit(self, record):
            posted.append(record)
            return True

    engine = _engine(
        FakeEmbedder([_unit(0, 0, 1)]), mode="enforce",
        alert_poster=RecordingPoster(),
    )
    engine.observe_entry("cam-1", _person(), "zone-r", "Restricted",
                         "restricted_entry", FRAME, NOW, now_mono=100.0)
    assert len(posted) == 1
    assert posted[0].severity == "critical"
    assert posted[0].identity_status == "not_enrolled"
    assert engine.counters.snapshot() == []


def test_shadow_counters_drain_to_aggregate_report():
    counters = ShadowCounters()
    counters.increment("would_be_violation", rule_code="zone_access_denied",
                       role_name="Worker", identity_status="identified")
    counters.increment("would_be_violation", rule_code="zone_access_denied",
                       role_name="Worker", identity_status="identified")
    counters.increment("unknown_counter_only", severity="routine",
                       identity_status="not_identifiable")
    report = counters.drain(NOW)
    assert counters.drain(NOW) is None  # window reset
    # Wire shape is the merged slice-1 backend's: {site_id, at,
    # counters[{outcome, rule_code, role_name, ...}]} — internal
    # kinds translate (unknown_counter_only -> unknown_alert).
    from worker.persons.role_engine import (
        build_shadow_counter_payload, validate_shadow_counter_payload,
    )
    payload = build_shadow_counter_payload(report, "site-1")
    assert validate_shadow_counter_payload(payload) is None
    assert set(payload) == {"site_id", "at", "counters"}
    by_outcome = {c["outcome"]: c for c in payload["counters"]}
    assert by_outcome["would_violate"]["count"] == 2
    assert by_outcome["would_violate"]["role_name"] == "Worker"
    assert by_outcome["unknown_alert"]["severity"] == "routine"


def test_unknown_alert_payload_and_poster_key():
    from worker.persons.role_engine import UnknownAlertRecord

    record = UnknownAlertRecord(
        episode_key="cam-1:zone-r:1:20261210T100000:abcd1234",
        camera_id="cam-1", zone_id="zone-r", zone_name="Restricted",
        zone_type="restricted_entry", severity="critical",
        identity_status="not_enrolled",
        first_seen_at=NOW, last_seen_at=NOW, sighting_count=3,
        missing_hairnet=True, rules_version="v1",
    )
    payload = build_unknown_alert_payload(record, "site-1")
    assert validate_unknown_alert_payload(payload) is None
    assert payload["ppe_observations"]["missing_hairnet"] is True
    # Merged backend field names (unknown fields are a 400 there).
    assert payload["snapshot_path"] == "" and payload["clip_path"] == ""
    assert "evidence_photo_ref" not in payload
    poster = UnknownAlertPoster("", "", "site-1", autostart=False)
    assert poster._payload_key(payload) == record.episode_key
    assert poster.on_duplicate == "replace"  # upsert by episode key
    assert validate_unknown_alert_payload({**payload, "severity": "loud"})


def test_registry_document_parses_roles_visits_and_mode():
    visit_id = str(uuid.uuid4())
    document = {
        "site_id": "site-1",
        "version": "v9",
        "mode": "shadow",
        "persons": [{
            "person_id": str(uuid.uuid4()), "business_id": "E-1",
            "full_name": "Worker One", "role_id": WORKER,
            "embeddings": [_wire(_unit(1, 0, 0))],
        }],
        "visits": [{
            "visit_id": visit_id, "visitor_name": "Guest",
            "role_id": VISITOR, "allowed_zone_ids": ["zone-wh-1"],
            "valid_from": (NOW - timedelta(hours=1)).isoformat(),
            "valid_until": (NOW + timedelta(hours=4)).isoformat(),
            "embeddings": [_wire(_unit(0, 0, 1))],
        }, {
            # No parseable expiry: never becomes a permanent entry.
            "visit_id": str(uuid.uuid4()), "role_id": VISITOR,
            "valid_until": "whenever", "embeddings": [_wire(_unit(0, 1, 0))],
        }],
        "roles": [
            {"id": WORKER, "name": "Worker", "default_access": "denied"},
            {"id": VISITOR, "name": "Visitor", "default_access": "denied"},
        ],
        "rules": [{"role_id": WORKER, "zone_type": "ppe_required",
                   "access": "allowed"}],
    }
    parsed = parse_registry_document_full(document, "site-1")
    assert parsed is not None
    assert parsed.persons[0].role_id == WORKER
    assert len(parsed.visits) == 1 and parsed.visits[0].visit_id == visit_id
    assert parsed.role_document.mode == "shadow"
    assert parsed.role_document.version == "v9"

    registry = PersonRegistry()
    registry.replace_all(parsed.persons, parsed.version,
                         visits=parsed.visits,
                         role_document=parsed.role_document)
    match, ambiguous = registry.match_identity(_unit(0, 0, 1), now=NOW)
    assert not ambiguous
    assert match.kind == "visit" and match.role_id == VISITOR
    assert match.allowed_zone_ids == ("zone-wh-1",)
    # After expiry the same face is unknown again, however stale the doc.
    match, _ = registry.match_identity(
        _unit(0, 0, 1), now=NOW + timedelta(hours=5))
    assert match is None
    # Before valid_from the visit does not match either.
    match, _ = registry.match_identity(
        _unit(0, 0, 1), now=NOW - timedelta(hours=2))
    assert match is None
    # Legacy match() stays persons-only.
    assert registry.match(_unit(0, 0, 1)) is None
    assert registry.match(_unit(1, 0, 0)).role_id == WORKER


def test_ambiguous_identity_names_nobody():
    registry = _registry()
    # Equally close to worker and boss: inside the margin.
    match, ambiguous = registry.match_identity(_unit(1, 1, 0), now=NOW)
    assert match is None and ambiguous
