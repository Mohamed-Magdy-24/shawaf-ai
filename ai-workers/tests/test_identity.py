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


def test_unidentified_ends_on_match_window_and_hard_cap():
    m = IncidentManager(CFG)
    m.violation(1, "cam1", 0)
    assert m.tick(31, {1: 0}) == [], "still inside the match window: the person may reappear on another camera"
    assert m.tick(119, {1: 0}) == []
    assert m.tick(121, {1: 0})[0].end_reason == "left"
    m.violation(2, "cam1", 1000)
    assert m.tick(1300, {2: 1299})[0].end_reason == "hard_cap"


# ---- coordinator: default off, anonymous path, face gate ----
import cv2
from worker.identity import IdentityCoordinator, IdentityFlags, appearance_embedding


def person(color):
    img = np.zeros((200, 80, 3), np.uint8)
    img[:100] = color[0]
    img[100:] = color[1]
    return img


RED_BLUE = ((0, 0, 200), (200, 0, 0))
GREEN_YEL = ((0, 200, 0), (0, 220, 220))


class FakeEngine:
    available = True
    def __init__(self, emb): self.emb, self.calls = emb, 0
    def analyse(self, img):
        self.calls += 1
        from types import SimpleNamespace
        return [SimpleNamespace(ok=True, embedding=self.emb)]


def test_everything_off_does_no_work_and_holds_nothing():
    eng = FakeEngine(vec(1)); g = Gallery(); g.set("E1", [vec(1)])
    c = IdentityCoordinator(IdentityFlags(), g, eng, CFG)
    assert c.observe("cam1", 1, person(RED_BLUE), 0) is None
    assert c.violation("cam1", 1, 0) is None and c.tick(100) == []
    assert eng.calls == 0 and not c._linkers[True].journeys and not c._linkers[False].journeys


def test_linking_on_face_off_never_names_anyone():
    eng = FakeEngine(vec(1)); g = Gallery(); g.set("E1", [vec(1)])
    c = IdentityCoordinator(IdentityFlags(False, True), g, eng, CFG)
    a = c.observe("cam1", 1, person(RED_BLUE), 0)
    b = c.observe("cam2", 5, person(RED_BLUE), 10)
    d = c.observe("cam2", 6, person(GREEN_YEL), 11)
    assert a.journey_id == b.journey_id != d.journey_id
    assert a.employee_id is None and eng.calls == 0


def test_face_on_names_with_confidence_and_stops_incident_10s_later():
    eng = FakeEngine(vec(1)); g = Gallery(); g.set("E1", [vec(1)])
    c = IdentityCoordinator(IdentityFlags(True, True), g, eng, CFG)
    c.observe("cam1", 1, person(RED_BLUE), 0)
    inc, created = c.violation("cam1", 1, 1); assert created
    who = c.observe("cam1", 1, person(RED_BLUE), 2)
    assert who.employee_id == "E1" and who.score > 0.99
    assert c.tick(10) == []
    assert c.tick(11)[0].end_reason == "identified"


def test_stranger_face_stays_person():
    eng = FakeEngine(vec(50)); g = Gallery(); g.set("E1", [vec(1)])
    c = IdentityCoordinator(IdentityFlags(True, False), g, eng, CFG)
    assert c.observe("cam1", 1, person(RED_BLUE), 0).employee_id is None


def test_reset_forgets_everything():
    c = IdentityCoordinator(IdentityFlags(False, True), Gallery(), None, CFG)
    c.observe("cam1", 1, person(RED_BLUE), 0); c.reset()
    assert not c._linkers[True].journeys


def test_appearance_distinguishes_clothing():
    a, b, d = (appearance_embedding(person(x)) for x in (RED_BLUE, RED_BLUE, GREEN_YEL))
    assert float(a @ b) > 0.99 and float(a @ d) < 0.5


def test_closed_incident_waits_for_clip_then_is_handed_over_once():
    eng = FakeEngine(vec(1)); g = Gallery(); g.set("E1", [vec(1)])
    c = IdentityCoordinator(IdentityFlags(True, True), g, eng, CFG)
    closed = []
    c.on_close.append(closed.append)
    c.observe("cam1", 1, person(RED_BLUE), 0)
    c.violation("cam1", 1, 1)
    c.observe("cam2", 9, person(RED_BLUE), 5)          # followed to a second camera
    c.tick(11)
    assert closed and c.take_finalised() == []         # clip not joined yet
    closed[0].finalised = True
    got = c.take_finalised()
    d = got[0].to_dict()
    assert d["employee_id"] == "E1" and d["end_reason"] == "identified" and d["cameras"] == ["cam1", "cam2"]
    assert {s["camera_id"] for s in d["sightings"]} == {"cam1", "cam2"}
    c.ack([d["id"]])
    assert c.take_finalised() == []


def test_capped_incident_is_identified_late_and_reported_again():
    m = IncidentManager(CFG)
    inc, _ = m.violation(1, "cam1", 0)
    done = m.tick(300, {1: 299})
    assert done[0].end_reason == "hard_cap" and done[0].employee_id is None
    late = m.identified(1, "E7", 310)
    assert late is inc and late.employee_id == "E7" and late.late and late.finalised
    assert m.identified(1, "E7", 311) is None, "reported once"


def test_capped_incident_is_forgotten_when_the_person_leaves_the_window():
    m = IncidentManager(CFG)
    m.violation(1, "cam1", 0)
    m.tick(300, {1: 299})
    assert 1 in m.watching
    m.tick(900, {})
    assert 1 not in m.watching
    assert m.identified(1, "E7", 901) is None


def test_incident_dict_carries_photo_only_when_there_is_one():
    m = IncidentManager(CFG)
    inc, _ = m.violation(1, "cam1", 0)
    assert inc.to_dict()["identity_photo"] == ""
    inc.identity_photo = b"\xff\xd8abc"
    assert inc.to_dict()["identity_photo"] == "/9hhYmM="


def test_unregistered_person_is_followed_across_three_cameras_into_one_incident():
    """Nobody is enrolled and face matching is off: the violator is still followed by appearance until they leave."""
    c = IdentityCoordinator(IdentityFlags(False, True), Gallery(), None, CFG)
    c.observe("cam1", 1, person(RED_BLUE), 0)
    inc, created = c.violation("cam1", 1, 1)
    assert created
    c.observe("cam1", 1, person(RED_BLUE), 5)
    c.observe("cam2", 7, person(RED_BLUE), 20)           # same clothes on the next camera
    bystander = c.observe("cam2", 8, person(GREEN_YEL), 21)
    c.observe("cam3", 3, person(RED_BLUE), 40)
    assert c.open_incident(bystander.journey_id) is None  # a different person never joins the incident
    assert inc.cameras == ["cam1", "cam2", "cam3"] and inc.employee_id is None
    assert c.tick(100) == []                              # still inside the match window: keep following
    done = c.tick(40 + CFG.journey_gap_sec + 1)
    assert [i.end_reason for i in done] == ["left"] and done[0].cameras == ["cam1", "cam2", "cam3"]
    assert done[0].uid == inc.uid
