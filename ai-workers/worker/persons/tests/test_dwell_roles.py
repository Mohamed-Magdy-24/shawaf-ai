"""Dwell role limits (ROLE_BASED_RULES s.2.4, slice 6).

Worker inherits the door threshold, a role limit overrides it,
0 means explicitly no limit (Management), unknowns never violate,
shadow counts and enforce emits — door crossings only.
"""
import base64
import uuid
from datetime import datetime, timezone
from types import SimpleNamespace

import numpy as np

from worker.persons.dwell import DwellDoorConfig, DwellTracker
from worker.persons.face_embedder import FaceCandidate
from worker.persons.poster import build_dwell_payload, validate_dwell_payload
from worker.persons.registry import EnrolledPerson, PersonRegistry
from worker.persons.role_engine import RoleRuleEngine
from worker.persons.roles import evaluate_dwell, parse_role_rules

WORKER = "role-worker"
MANAGEMENT = "role-management"
NOW = datetime(2026, 12, 11, 10, 0, tzinfo=timezone.utc)
FRAME = np.zeros((240, 320, 3), dtype=np.uint8)
DOOR_THRESHOLD = 600.0  # 10 minutes


def _unit(*values):
    v = np.asarray(values, dtype=np.float32)
    return v / np.linalg.norm(v)


def _doc(mode="shadow", worker_dwell=None, rules=()):
    worker = {"id": WORKER, "name": "Worker", "is_system": True,
              "default_access": "denied", "default_mask_required": True,
              "default_hairnet_required": True}
    if worker_dwell is not None:
        worker["dwell_limit_min"] = worker_dwell
    return parse_role_rules({
        "mode": mode,
        "roles": [
            worker,
            {"id": MANAGEMENT, "name": "Management", "is_system": True,
             "default_access": "allowed", "default_mask_required": False,
             "default_hairnet_required": False, "dwell_limit_min": 0},
        ],
        "rules": list(rules),
    }, version="v9")


def _registry(mode="shadow", **doc_kwargs):
    registry = PersonRegistry(match_threshold=0.35, match_margin=0.05)
    registry.replace_all(
        [
            EnrolledPerson(str(uuid.uuid4()), "E-1", "Worker One",
                           (_unit(1, 0, 0),), role_id=WORKER),
            EnrolledPerson(str(uuid.uuid4()), "E-2", "Boss",
                           (_unit(0, 1, 0),), role_id=MANAGEMENT),
        ],
        version="v9",
        role_document=_doc(mode, **doc_kwargs),
    )
    return registry


class FakeEmbedder:
    available = True

    def __init__(self, queue):
        self.queue = list(queue)

    def faces(self, image_bgr):
        embedding = self.queue.pop(0) if self.queue else None
        if embedding is None:
            return []
        return [FaceCandidate(
            box=(20.0, 20.0, 80.0, 90.0), det_score=0.95,
            sharpness=100.0, embedding=embedding,
        )]


def _person(track_id=1):
    return SimpleNamespace(x1=0.0, y1=0.0, x2=100.0, y2=200.0,
                           label="person", track_id=track_id)


def _engine(embedder, mode="shadow", **doc_kwargs):
    return RoleRuleEngine(_registry(mode, **doc_kwargs), embedder, enabled=True)


def _counts(engine):
    return {(c["kind"], c["rule_code"]): c["count"]
            for c in engine.counters.snapshot()}


# -- pure evaluator -----------------------------------------------------------


def test_worker_inherits_door_threshold():
    ev = evaluate_dwell(_doc(), WORKER, 601.0, DOOR_THRESHOLD)
    assert ev.limit_sec == DOOR_THRESHOLD
    assert ev.over_limit and ev.rule_code == "dwell_over_limit"
    assert not evaluate_dwell(_doc(), WORKER, 600.0, DOOR_THRESHOLD).over_limit


def test_role_limit_overrides_door_threshold_both_ways():
    doc = _doc(worker_dwell=5)  # 5 min, stricter than the 10 min door
    ev = evaluate_dwell(doc, WORKER, 400.0, DOOR_THRESHOLD)
    assert ev.limit_sec == 300.0 and ev.over_limit
    assert not ev.over_door_threshold
    doc = _doc(worker_dwell=20)  # looser than the door
    ev = evaluate_dwell(doc, WORKER, 900.0, DOOR_THRESHOLD)
    assert ev.limit_sec == 1200.0 and not ev.over_limit
    assert ev.over_door_threshold  # legacy fact kept beside the verdict


def test_zero_means_no_limit_not_inherit():
    ev = evaluate_dwell(_doc(), MANAGEMENT, 99999.0, DOOR_THRESHOLD)
    assert ev.limit_sec is None and not ev.over_limit
    assert ev.over_door_threshold


def test_matrix_cell_beats_role_default():
    doc = _doc(worker_dwell=20, rules=[
        {"role_id": WORKER, "zone_type": "loitering_watch",
         "dwell_limit_min": 3},
    ])
    ev = evaluate_dwell(doc, WORKER, 400.0, DOOR_THRESHOLD,
                        zone_type="loitering_watch")
    assert ev.limit_sec == 180.0 and ev.over_limit


def test_unknown_role_invents_no_verdict():
    assert evaluate_dwell(_doc(), "role-gone", 9999.0, DOOR_THRESHOLD) is None


# -- engine: identify at entry, judge at close ---------------------------------


def test_shadow_counts_would_be_dwell_violation():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]), worker_dwell=5)
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    verdict = engine.dwell_verdict("door-bath", 1, 400.0, DOOR_THRESHOLD, NOW)
    assert verdict.over_limit and verdict.rule_code == "dwell_over_limit"
    assert verdict.role_name == "Worker" and verdict.rules_version == "v9"
    assert verdict.person_business_id == "E-1"
    assert _counts(engine)[("would_be_violation", "dwell_over_limit")] == 1
    # Consumed: a second verdict for the same stay invents nothing.
    assert engine.dwell_verdict("door-bath", 1, 400.0, DOOR_THRESHOLD, NOW) is None


def test_management_over_door_threshold_is_suppression():
    engine = _engine(FakeEmbedder([_unit(0, 1, 0)]))
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    verdict = engine.dwell_verdict("door-bath", 1, 3600.0, DOOR_THRESHOLD, NOW)
    assert verdict.limit_sec is None and not verdict.over_limit
    assert _counts(engine)[("suppression", "")] == 1


def test_unknown_dwell_never_violates():
    engine = _engine(FakeEmbedder([_unit(0, 0, 1)]))  # clear face, no match
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    assert engine.dwell_verdict("door-bath", 1, 9999.0, DOOR_THRESHOLD, NOW) is None
    counts = _counts(engine)
    assert counts[("unknown_counter_only", "")] == 1
    assert not any(k[0] == "would_be_violation" for k in counts)


class _ViolationPoster:
    def __init__(self):
        self.records = []

    def submit(self, record):
        self.records.append(record)
        return True


def test_enforce_emits_violation_shadow_counts_only():
    poster = _ViolationPoster()
    engine = RoleRuleEngine(
        _registry("enforce", worker_dwell=5), FakeEmbedder([_unit(1, 0, 0)]),
        enabled=True, violation_poster=poster)
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    engine.dwell_verdict("door-bath", 1, 400.0, DOOR_THRESHOLD, NOW)
    assert len(poster.records) == 1
    record = poster.records[0]
    assert record.rule_code == "dwell_over_limit"
    assert record.zone_id == "door-bath" and record.camera_id == "cam-1"
    assert record.person_business_id == "E-1"
    assert record.role_name == "Worker" and record.rules_version == "v9"
    assert ("would_be_violation", "dwell_over_limit") not in _counts(engine)

    poster = _ViolationPoster()
    engine = RoleRuleEngine(
        _registry("shadow", worker_dwell=5), FakeEmbedder([_unit(1, 0, 0)]),
        enabled=True, violation_poster=poster)
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    engine.dwell_verdict("door-bath", 1, 400.0, DOOR_THRESHOLD, NOW)
    assert poster.records == []
    assert _counts(engine)[("would_be_violation", "dwell_over_limit")] == 1


def test_mode_off_is_inert():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]), mode="off",
                     worker_dwell=5)
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    assert engine.dwell_verdict("door-bath", 1, 400.0, DOOR_THRESHOLD, NOW) is None
    assert engine.counters.snapshot() == []


# -- tracker integration --------------------------------------------------------


class _Poster:
    def __init__(self):
        self.episodes = []

    def submit(self, episode):
        self.episodes.append(episode)
        return True


def _event(kind, at, track_id=1):
    return SimpleNamespace(kind=kind, door_id="door-bath",
                           track_id=track_id, at=at)


def test_tracker_carries_verdict_and_payload_validates():
    engine = _engine(FakeEmbedder([_unit(1, 0, 0)]), worker_dwell=5)
    poster = _Poster()
    tracker = DwellTracker(
        poster,
        doors={"door-bath": DwellDoorConfig("door-bath", DOOR_THRESHOLD)},
        enabled=True,
        role_verdict=engine.dwell_verdict,
    )
    engine.observe_dwell_entry("cam-1", "door-bath", _person(), FRAME, NOW,
                               now_mono=100.0)
    tracker.observe(_event("entry", 100.0), NOW)
    episode = tracker.observe(_event("exit", 500.0), NOW)
    assert episode.duration_sec == 400.0
    assert not episode.over_threshold       # door fact: 400 < 600
    assert episode.over_limit               # role fact: 400 > 300
    assert episode.limit_sec == 300.0
    assert episode.rule_code == "dwell_over_limit"
    assert episode.person_id == "E-1"       # identified at entry
    payload = build_dwell_payload(episode, str(uuid.uuid4()))
    assert payload["over_limit"] is True and payload["limit_sec"] == 300.0
    assert validate_dwell_payload(payload) is None


def test_tracker_without_engine_is_legacy():
    poster = _Poster()
    tracker = DwellTracker(
        poster,
        doors={"door-bath": DwellDoorConfig("door-bath", DOOR_THRESHOLD)},
        enabled=True,
    )
    tracker.observe(_event("entry", 100.0), NOW)
    episode = tracker.observe(_event("exit", 900.0), NOW)
    assert episode.over_threshold and episode.over_limit
    assert episode.limit_sec is None and episode.rule_code == ""
    payload = build_dwell_payload(episode, str(uuid.uuid4()))
    assert validate_dwell_payload(payload) is None
