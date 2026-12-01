from worker.factory_rules import RULE_CLASSES, SignalVote, active_kinds, capabilities, runnable


def d(label, box=(0, 0, 50, 50), s=0.9):
    return {"label": label, "box": list(box), "score": s}


class FakeDetector:
    def __init__(self, usable):
        self._u = set(usable)

    def usable(self, c):
        return c in self._u


ALL = set(RULE_CLASSES)


def test_bare_head_raises_head_cover_only_when_that_rule_is_runnable():
    assert active_kinds([d("no_head_cover")], ALL) == {"head_cover"}
    assert active_kinds([d("no_head_cover")], {"face_mask"}) == set()


def test_cigarette_needs_a_person_and_sits_in_the_upper_body():
    person = d("person", (0, 0, 100, 300))
    assert active_kinds([person, d("cigarette", (40, 60, 10, 10))], ALL) == {"smoking"}
    assert active_kinds([person, d("cigarette", (40, 250, 10, 10))], ALL) == set()   # in a trouser pocket height
    assert active_kinds([d("cigarette", (40, 60, 10, 10))], ALL) == set()            # nobody there


def test_fire_or_smoke_anywhere():
    assert active_kinds([d("smoke")], ALL) == {"fire_smoke"}


def test_rule_is_offered_only_when_its_classes_are_trained():
    det = FakeDetector({"no_helmet", "fire", "smoke"})
    assert set(capabilities(det)) == {"ppe_zone", "fire_smoke"}
    assert runnable(det, ["ppe_zone", "smoking", "unknown"]) == {"ppe_zone"}


def test_vote_needs_consecutive_samples_then_rests():
    v = SignalVote(confirm=3, cooldown_sec=100)
    assert v.update(0, {"smoking"}) == [] and v.update(1, {"smoking"}) == []
    assert v.update(2, {"smoking"}) == ["smoking"]
    assert [v.update(t, {"smoking"}) for t in (3, 4, 5)] == [[], [], []]       # inside the cooldown
    assert v.update(200, {"smoking"}) == ["smoking"]                           # still there after the rest: raised again
    assert v.update(201, set()) == [] and v.update(202, {"smoking"}) == []      # a gap resets the count


def test_extra_models_advertise_only_what_the_factory_model_can_run():
    from worker.extra_models import ExtraModels
    em = ExtraModels(factory=FakeDetector({"no_helmet", "cigarette", "person"}))
    assert em.capabilities(coco_vehicles=False) == ["ppe_zone", "smoking"]
    assert ExtraModels().capabilities(coco_vehicles=False) == []


def test_smoking_validation_rejects_weak_oversized_and_tiny_boxes():
    person = d("person", (0, 0, 100, 300))
    ok = d("cigarette", (40, 60, 10, 10), 0.9)
    assert active_kinds([person, ok], ALL) == {"smoking"}
    assert active_kinds([person, d("cigarette", (40, 60, 10, 10), 0.40)], ALL) == set()   # below the smoking score
    assert active_kinds([person, d("cigarette", (10, 10, 80, 120), 0.9)], ALL) == set()   # as big as the torso
    assert active_kinds([person, d("cigarette", (40, 60, 1, 1), 0.9)], ALL) == set()      # a speck
    far = d("person", (500, 0, 100, 300))
    assert active_kinds([far, ok], ALL) == set()                                           # not on anybody


def test_cigarette_must_belong_to_one_person_not_just_any():
    a, b = d("person", (0, 0, 100, 300)), d("person", (300, 0, 100, 300))
    assert active_kinds([a, b, d("cigarette", (340, 50, 10, 10))], ALL) == {"smoking"}
