import io
import json
import os
import zipfile

import cv2
import numpy as np
import pytest

from shawaf_train import registry
from shawaf_train.feedback import dropped_classes, ingest
from shawaf_train.prepare import prepare, split_for
from shawaf_train.retrain import cycle

CLASSES = ["person", "helmet", "no_helmet"]
RULES = [{"match": "ppe", "drop": ["helmet", "no_helmet"]}, {"match": "safety.ppe", "drop": ["helmet", "no_helmet"]}]


def jpeg(value=100):
    return cv2.imencode(".jpg", np.full((60, 80, 3), value, np.uint8))[1].tobytes()


def export_zip(items):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        entries = []
        for i, (vid, typ, verdict) in enumerate(items):
            z.writestr(f"images/{vid}.jpg", jpeg(i * 8))
            entries.append({"violation_id": vid, "type": typ, "verdict": verdict, "image": f"images/{vid}.jpg"})
        z.writestr("manifest.json", json.dumps({"skipped_no_clean_frame": 4, "items": entries}))
    return buf.getvalue()


def feedback_cfg(tmp_path):
    return {"classes": CLASSES, "feedback": {"inbox": str(tmp_path / "inbox"), "label_conf": 0.5, "type_classes": RULES}}


def test_type_rules_match_by_prefix():
    assert dropped_classes("PPE_VIOLATION", RULES) == ["helmet", "no_helmet"]
    assert dropped_classes("ZONE_INTRUSION", RULES) is None


def test_wrong_alarm_keeps_other_classes_and_drops_the_alarm_classes(tmp_path):
    cfg = feedback_cfg(tmp_path)
    dets = [{"label": "person", "box": [10, 10, 20, 40], "score": 0.9},
            {"label": "no_helmet", "box": [12, 10, 10, 10], "score": 0.9},
            {"label": "person", "box": [50, 10, 10, 10], "score": 0.2}]     # below label_conf
    counts = ingest(cfg, export_zip([("v1", "ppe.missing.helmet", "wrong")]), lambda jpg: dets)
    assert counts["hard"] == 1 and counts["skipped_no_clean_frame"] == 4
    lines = open(tmp_path / "inbox" / "hard" / "labels" / "fb_v1.txt").read().split("\n")
    assert len(lines) == 1 and lines[0].startswith("0 ")          # only the person survives
    assert (tmp_path / "inbox" / "hard" / "classes.txt").read_text().split() == CLASSES


def test_wrong_alarm_without_a_model_is_an_empty_negative(tmp_path):
    ingest(feedback_cfg(tmp_path), export_zip([("v1", "ppe.missing.helmet", "wrong")]), None)
    assert (tmp_path / "inbox" / "hard" / "labels" / "fb_v1.txt").read_text() == ""


def test_correct_and_unknown_types_never_reach_training(tmp_path):
    cfg = feedback_cfg(tmp_path)
    counts = ingest(cfg, export_zip([("v1", "ppe.missing.helmet", "correct"), ("v2", "ZONE_INTRUSION", "wrong"), ("v3", "ppe.x", "")]), lambda j: [])
    assert counts["to_label"] == 2 and counts["hard"] == 0 and counts["skipped_unknown_type"] == 1
    assert os.listdir(tmp_path / "inbox" / "hard" / "images") == []


def test_feedback_images_never_enter_the_frozen_test_split(tmp_path):
    fractions = {"train": 0.8, "val": 0.1, "test": 0.1}
    picks = {split_for(f"k{i}", fractions, 7, ["train", "val"]) for i in range(500)}
    assert picks == {"train", "val"}
    inbox = tmp_path / "fb"
    ingest({"classes": CLASSES, "feedback": {"inbox": str(inbox), "label_conf": 0.5, "type_classes": RULES}},
           export_zip([(f"v{i}", "ppe.a", "wrong") for i in range(30)]), None)
    cfg = {"classes": CLASSES, "sources": {"feedback": {"format": "yolo", "path": str(inbox / "hard"), "splits": {"train": "."}, "names_from": "classes.txt",
                                                         "class_map": {c: c for c in CLASSES}, "keep_empty": True, "assign_splits": ["train", "val"]}},
           "data": {"work_dir": str(tmp_path / "out"), "seed": 3, "split_fractions": fractions, "min_box_px": 4, "max_images_per_source": 0}}
    m = prepare(cfg)
    assert m["images"]["test"] == 0 and m["images"]["train"] + m["images"]["val"] == 30
    assert m["sources"]["feedback"]["status"] == "used"


# ---- registry -------------------------------------------------------------------------------------------------

RULES_REG = {"min_test_boxes": 10, "max_class_drop": 0.02, "min_mean_gain": 0.01, "max_speed_ratio": 1.25}


def report(**ap50):
    return {"classes": {c: {"ap50": v, "n_gt": 50, "train_boxes": 100} for c, v in ap50.items()}, "speed_cpu": {"median_ms": 10.0}}


def test_better_model_is_accepted():
    ok, _, nums = registry.compare(report(a=0.5, b=0.6), report(a=0.55, b=0.62), RULES_REG)
    assert ok and nums["mean_ap50_gain"] == pytest.approx(0.035)


def test_one_regressed_class_blocks_the_swap_even_when_the_mean_rises():
    ok, why, _ = registry.compare(report(a=0.5, b=0.6), report(a=0.40, b=0.9), RULES_REG)
    assert not ok and "a lost" in why


def test_tiny_gain_and_slow_model_are_rejected():
    assert not registry.compare(report(a=0.5), report(a=0.505), RULES_REG)[0]
    slow = report(a=0.7)
    slow["speed_cpu"]["median_ms"] = 20.0
    assert "slower" in registry.compare(report(a=0.5), slow, RULES_REG)[1]


def test_classes_without_enough_test_boxes_decide_nothing():
    thin = {"classes": {"a": {"ap50": 0.9, "n_gt": 2, "train_boxes": 5}}}
    ok, why, _ = registry.compare(report(a=0.1), thin, RULES_REG)
    assert not ok and "no class" in why


def make_model(d, tag):
    os.makedirs(d, exist_ok=True)
    open(os.path.join(d, "model.onnx"), "w").write(tag)
    json.dump({"name": tag}, open(os.path.join(d, "model.json"), "w"))


def reg_cfg(tmp_path):
    return {"registry": {**RULES_REG, "active_dir": str(tmp_path / "active"), "versions_dir": str(tmp_path / "versions"), "keep_versions": 2},
            "export": {"out_dir": str(tmp_path / "cand")}}


def test_promote_swaps_archives_and_rolls_back(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["registry"]["active_dir"], "old")
    make_model(cfg["export"]["out_dir"], "new")
    scores = {cfg["registry"]["active_dir"]: report(a=0.5), cfg["export"]["out_dir"]: report(a=0.6)}
    res = registry.promote(cfg, lambda d: scores[d])
    assert res["promoted"] and (tmp_path / "active" / "model.onnx").read_text() == "new"
    back = registry.rollback(cfg)
    assert (tmp_path / "active" / "model.onnx").read_text() == "old" and back["restored"]
    registry.rollback(cfg)                                       # a second rollback undoes the first
    assert (tmp_path / "active" / "model.onnx").read_text() == "new"


def test_worse_candidate_leaves_the_active_model_untouched(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["registry"]["active_dir"], "old")
    make_model(cfg["export"]["out_dir"], "bad")
    scores = {cfg["registry"]["active_dir"]: report(a=0.6), cfg["export"]["out_dir"]: report(a=0.4)}
    assert not registry.promote(cfg, lambda d: scores[d])["promoted"]
    assert (tmp_path / "active" / "model.onnx").read_text() == "old"
    assert not os.path.isdir(tmp_path / "versions")
    with pytest.raises(SystemExit):
        registry.rollback(cfg)


def test_first_model_is_installed_without_a_comparison(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["export"]["out_dir"], "first")
    assert registry.promote(cfg, lambda d: report(a=0.3))["promoted"]
    assert (tmp_path / "active" / "model.onnx").read_text() == "first"


def test_old_versions_are_pruned(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["registry"]["active_dir"], "v0")
    for i in range(4):
        make_model(cfg["export"]["out_dir"], f"v{i + 1}")
        ap = {cfg["registry"]["active_dir"]: report(a=0.1 * (i + 1)), cfg["export"]["out_dir"]: report(a=0.1 * (i + 2))}
        assert registry.promote(cfg, lambda d: ap[d])["promoted"]
    assert len(registry._history(str(tmp_path / "versions"))) == 2


# ---- cycle ----------------------------------------------------------------------------------------------------

def test_cycle_runs_the_steps_in_order_and_warm_starts_from_the_live_checkpoint(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["registry"]["active_dir"], "old")
    open(tmp_path / "active" / "checkpoint.pt", "w").write("ck")
    calls = []

    def export(ck):
        calls.append("export")
        make_model(cfg["export"]["out_dir"], "new")

    def train(warm):
        calls.append(("train", warm))
        p = tmp_path / "last.pt"
        p.write_text("w")
        return str(p)
    scores = {cfg["registry"]["active_dir"]: report(a=0.5), cfg["export"]["out_dir"]: report(a=0.7)}
    steps = {"ingest": lambda: calls.append("ingest") or {"hard": 3}, "prepare": lambda: calls.append("prepare") or {"train": 9},
             "train": train, "export": export, "evaluate": lambda d: scores[d]}
    out = cycle(cfg, steps)
    assert calls[0] == "ingest" and calls[1] == "prepare" and calls[2] == ("train", str(tmp_path / "active" / "checkpoint.pt")) and calls[3] == "export"
    assert out["decision"]["promoted"] and out["warm_start"]
    assert (tmp_path / "active" / "checkpoint.pt").read_text() == "w"       # the live checkpoint is now the new one


def test_dry_run_never_swaps(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["registry"]["active_dir"], "old")
    steps = {"prepare": lambda: {}, "train": lambda w: str(tmp_path / "x.pt"), "evaluate": lambda d: report(a=0.9 if "cand" in d else 0.2),
             "export": lambda ck: make_model(cfg["export"]["out_dir"], "new")}
    (tmp_path / "x.pt").write_text("w")
    out = cycle(cfg, steps, dry_run=True)
    assert out["decision"]["would_promote"] and (tmp_path / "active" / "model.onnx").read_text() == "old"


def test_test_split_does_not_change_when_the_image_cap_changes(tmp_path):
    from tests.test_pipeline_data import make_yolo
    src = tmp_path / "src"
    make_yolo(str(src), ["thing"], 12)
    base = {"classes": ["a"], "sources": {"s": {"format": "yolo", "path": str(src), "names": ["thing"], "class_map": {"thing": "a"}, "splits": {"train": "train", "test": "test"}}},
            "data": {"work_dir": str(tmp_path / "out"), "seed": 1, "split_fractions": {"train": 0.8, "val": 0.1, "test": 0.1}, "min_box_px": 4}}

    def test_files(cap):
        base["data"]["max_images_per_source"] = cap
        prepare(base)
        return sorted(os.listdir(tmp_path / "out" / "test" / "images")), len(os.listdir(tmp_path / "out" / "train" / "images"))
    small, n_small = test_files(3)
    large, n_large = test_files(0)
    assert small == large and n_small == 3 and n_large == 12
