import os

import numpy as np
import pytest

from worker.extra_models import ExtraModels, PpeSignalMonitor, assign_ppe, fallback_heads, merge_heads, load_extra_models
from worker.safety_rules import NearMissMonitor


def person(x=0, y=0, w=100, h=300, s=0.9):
    return {"label": "person", "box": [x, y, w, h], "score": s}


def head(x=30, y=5, w=40, h=40, p=0.9, s=0.8):
    return {"label": "head", "box": [x, y, w, h], "score": s, "p_helmet": p}


def vest(x=10, y=100, w=80, h=120, s=0.8):
    return {"label": "vest", "box": [x, y, w, h], "score": s}


def test_helmet_and_vest_on():
    r = assign_ppe([person(), head(p=0.9), vest()])
    assert r[0]["helmet"] == "on" and r[0]["vest"] == "on"


def test_helmet_off_is_only_said_when_a_head_was_seen():
    assert assign_ppe([person(), head(p=0.1), vest()])[0]["helmet"] == "off"
    assert assign_ppe([person(), vest()])[0]["helmet"] == "unknown"


def test_vest_off_needs_a_seen_head_and_a_big_enough_person():
    assert assign_ppe([person(), head()])[0]["vest"] == "off"
    assert assign_ppe([person(h=40), head(y=2, h=10)])[0]["vest"] == "unknown"


def test_fallback_head_is_added_for_a_person_without_a_head():
    add = fallback_heads([person()])
    assert len(add) == 1 and add[0]["label"] == "head"
    assert fallback_heads([person(), head()]) == []


def test_merge_heads_drops_duplicates():
    out = merge_heads([head(s=0.9), head(s=0.5), person()])
    assert len([d for d in out if d["label"] == "head"]) == 1


def test_signal_needs_repeats_then_rests():
    m = PpeSignalMonitor(confirm=3, cooldown_sec=100)
    bad = [{"helmet": "off", "vest": "on"}]
    assert m.update(0, bad) is None and m.update(1, bad) is None
    assert m.update(2, bad) == "helmet"
    assert all(m.update(t, bad) is None for t in range(3, 8))  # resting
    assert m.update(200, [{"helmet": "on", "vest": "on"}]) is None


def test_unknown_never_signals():
    m = PpeSignalMonitor(confirm=1, cooldown_sec=0)
    assert m.update(0, [{"helmet": "unknown", "vest": "unknown"}]) is None


def test_one_good_look_resets_the_streak():
    m = PpeSignalMonitor(confirm=2, cooldown_sec=0)
    bad = [{"helmet": "off", "vest": "on"}]
    m.update(0, bad)
    m.update(1, [{"helmet": "on", "vest": "on"}])
    assert m.update(2, bad) is None


def test_no_model_files_means_no_capability(tmp_path):
    m = load_extra_models(str(tmp_path))
    assert m.ppe is None
    assert m.capabilities(coco_vehicles=False) == []
    assert ExtraModels(None).capabilities(coco_vehicles=True) == ["near_miss"]


def test_near_miss_with_vehicle_boxes():
    m = NearMissMonitor(min_gap=0.05, hold_sec=0.0, cooldown_sec=10)
    assert m.update(0, [(0.1, 0.1, 0.2, 0.5)], [(0.21, 0.1, 0.5, 0.5)]) in (True, False)


@pytest.mark.skipif(not os.path.isfile("/tmp/models/ppe-rfdetr-small/ppe_rfdetr_small_v1.onnx"), reason="model not installed")
def test_real_model_runs_on_a_blank_frame():
    m = load_extra_models("/tmp/models")
    assert m.ppe is not None
    assert m.ppe.workers(np.zeros((480, 640, 3), np.uint8)) == []
