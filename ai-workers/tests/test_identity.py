import numpy as np
from worker.identity import (Gallery, IdentityConfig, IncidentManager, JourneyLinker, face_quality_ok)

CFG = IdentityConfig(face_match_threshold=0.35, face_margin=0.05, reid_threshold=0.8, journey_gap_sec=120,
                     journey_exit_sec=30, stop_after_identify_sec=10, incident_hard_cap_sec=300)


def vec(seed, noise=0.0, base=None):
    r = np.random.RandomState(seed)
    v = r.randn(64) if base is None else base + noise * r.randn(64)
    return v


def test_quality_gate_reasons():
    assert face_quality_ok(CFG, 100, 0.95, 80) == (True, "")
    assert face_quality_ok(CFG, 20, 0.95, 80)[1] == "face too small"
    assert face_quality_ok(CFG, 100, 0.3, 80)[1] == "low detector confidence"
    assert face_quality_ok(CFG, 100, 0.95, 5)[1] == "too blurry"


def test_gallery_match_and_reject():
    a, b = vec(1), vec(2)
    g = Gallery(); g.set("E1", [a]); g.set("E2", [b])
    assert g.match(vec(0, 0.2, a), CFG)[0] == "E1"
    assert g.match(vec(99), CFG) is None          # stranger
    g.remove("E1"); assert g.match(a, CFG) is None  # deleted employee never matches


def test_gallery_ambiguous_is_not_named():
    a = vec(1); g = Gallery(); g.set("E1", [a]); g.set("E2", [a + 1e-3])
    assert g.match(a, CFG) is None


def test_journey_links_across_cameras_and_splits_strangers():
    jl = JourneyLinker(CFG); p = vec(5)
    j1 = jl.observe("cam1", 1, p, 0)
    j1b = jl.observe("cam1", 1, vec(0, 0.05, p), 1)
    j2 = jl.observe("cam2", 7, vec(0, 0.05, p), 20)
    other = jl.observe("cam2", 8, vec(77), 21)
    assert j1 == j1b == j2 and other != j1
    assert set(jl.journeys[j1].cameras) == {"cam1", "cam2"}


def test_journey_not_linked_after_gap():
    jl = JourneyLinker(CFG); p = vec(5)
    a = jl.observe("cam1", 1, p, 0)
    b = jl.observe("cam2", 1, p, 500)
    assert a != b


def test_incident_stops_10s_after_identification_and_new_one_on_reviolation():
    m = IncidentManager(CFG)
    inc, created = m.violation(1, "cam1", 0); assert created
    _, again = m.violation(1, "cam2", 5); assert not again and inc.cameras == ["cam1", "cam2"]
    m.identified(1, "E1", 8)
    assert m.tick(17, {1: 17}) == []
    done = m.tick(18, {1: 18})
    assert done[0].end_reason == "identified" and done[0].employee_id == "E1"
    inc2, created2 = m.violation(1, "cam1", 40)
    assert created2 and inc2.incident_id != inc.incident_id


def test_unidentified_ends_on_exit_timeout_and_hard_cap():
    m = IncidentManager(CFG)
    m.violation(1, "cam1", 0)
    assert m.tick(29, {1: 0}) == []
    assert m.tick(31, {1: 0})[0].end_reason == "left"
    m.violation(2, "cam1", 1000)
    assert m.tick(1300, {2: 1299})[0].end_reason == "hard_cap"
