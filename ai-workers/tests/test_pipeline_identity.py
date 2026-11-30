"""Pipeline identity wiring with synthetic frames only: no photos, no real faces, no models."""
from types import SimpleNamespace
import numpy as np
from worker.identity import Gallery, IdentityConfig, IdentityCoordinator, IdentityFlags
from test_tracker_overlay import make, det

FRAME = np.full((576, 704, 3), 90, np.uint8)
EMB = np.random.RandomState(3).randn(64)


class Engine:
    available = True
    def __init__(self): self.calls = 0
    def analyse(self, img):
        self.calls += 1
        return [SimpleNamespace(ok=True, embedding=EMB)]


def setup(face, cross, enrolled=True):
    eng, g, fl = Engine(), Gallery(), IdentityFlags(face, cross)
    if enrolled:
        g.set("EMP1", [EMB])
    p = make([det(70, 57, 352, 288)])
    p.identity = IdentityCoordinator(fl, g, eng, IdentityConfig(face_match_threshold=0.35))
    return p, eng


def test_default_off_overlay_is_anonymous_and_no_face_work():
    p, eng = setup(False, False)
    p._detect(FRAME)
    d = p.get_overlay()["detections"][0]
    assert d["label"] == "person" and "employee_id" not in d and "journey_id" not in d
    assert eng.calls == 0 and p._lead_for([]) == ("", 0.0)


def test_cross_camera_only_adds_journey_but_never_a_name():
    p, eng = setup(False, True)
    p._detect(FRAME)
    d = p.get_overlay()["detections"][0]
    assert "journey_id" in d and "employee_id" not in d and eng.calls == 0


def test_face_on_overlay_carries_lead_with_confidence_and_event_claim():
    p, eng = setup(True, False)
    p._detect(FRAME)
    d = p.get_overlay()["detections"][0]
    assert d["employee_id"] == "EMP1" and d["identity_confidence"] > 0.99 and d["label"] == "person"
    dets = [SimpleNamespace(track_id=d["track_id"])]
    lead_id, lead_score = p._lead_for(dets)
    assert lead_id == "EMP1" and 0 < lead_score <= 1


def test_face_on_but_nobody_enrolled_stays_person():
    p, eng = setup(True, False, enrolled=False)
    p._detect(FRAME)
    assert "employee_id" not in p.get_overlay()["detections"][0] and eng.calls == 0


def test_person_with_an_open_incident_is_flagged_violating_and_others_are_not():
    p, _ = setup(False, True)
    p._detect(FRAME)
    d = p.get_overlay()["detections"][0]
    assert d["violating"] is False
    p.identity.violation(p.camera_id, d["track_id"], 1.0)  # the same journey now has an open incident
    p._detect(FRAME)
    assert p.get_overlay()["detections"][0]["violating"] is True
