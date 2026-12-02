import io
import json
import os
import zipfile

import cv2
import numpy as np
import pytest

from shawaf_train import registry
from shawaf_train.feedback import approve, ingest
from shawaf_train.prepare import prepare, split_for
from shawaf_train.retrain import cycle

CLASSES = ["person", "helmet", "no_helmet"]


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
    return {"classes": CLASSES, "feedback": {"inbox": str(tmp_path / "inbox"), "label_conf": 0.5}}


def test_no_verdict_becomes_a_label_by_itself(tmp_path):
    cfg = feedback_cfg(tmp_path)
    dets = [{"label": "person", "box": [10, 10, 20, 40], "score": 0.9},
            {"label": "no_helmet", "box": [12, 10, 10, 10], "score": 0.9},
            {"label": "person", "box": [50, 10, 10, 10], "score": 0.2}]     # below label_conf
    counts = ingest(cfg, export_zip([("v1", "ppe.missing.helmet", "wrong"), ("v2", "ppe.missing.helmet", "correct"), ("v3", "zone", "unsure")]), lambda jpg: dets)
    assert counts["wrong"] == 1 and counts["to_label"] == 2 and counts["skipped_no_clean_frame"] == 4
    inbox = tmp_path / "inbox"
    lines = open(inbox / "to_label" / "labels" / "fb_v1.txt").read().split("\n")
    assert len(lines) == 2                         # the wrong alarm's boxes are all kept as a starting point, nothing is dropped
    assert os.listdir(inbox / "reviewed" / "images") == []           # nothing is training data until a person approves it
    v = json.load(open(inbox / "to_label" / "verdicts.json"))
    assert v["fb_v1"]["verdict"] == "wrong" and v["fb_v3"]["verdict"] == "unsure"
    assert (inbox / "to_label" / "classes.txt").read_text().split() == CLASSES


def test_wrong_alarm_without_a_model_waits_for_review_with_no_boxes(tmp_path):
    ingest(feedback_cfg(tmp_path), export_zip([("v1", "ppe.missing.helmet", "wrong")]), None)
    assert (tmp_path / "inbox" / "to_label" / "labels" / "fb_v1.txt").read_text() == ""


def test_only_approved_frames_move_into_reviewed(tmp_path):
    cfg = feedback_cfg(tmp_path)
    ingest(cfg, export_zip([("v1", "ppe", "wrong"), ("v2", "ppe", "correct")]), None)
    out = approve(cfg, ["fb_v1", "fb_nope"])
    assert out == {"approved": ["fb_v1"], "not_found": ["fb_nope"]}
    reviewed = tmp_path / "inbox" / "reviewed"
    assert os.listdir(reviewed / "images") == ["fb_v1.jpg"] and os.listdir(reviewed / "labels") == ["fb_v1.txt"]
    assert os.listdir(tmp_path / "inbox" / "to_label" / "images") == ["fb_v2.jpg"]


def test_feedback_images_never_enter_the_frozen_test_split(tmp_path):
    fractions = {"train": 0.8, "val": 0.1, "test": 0.1}
    picks = {split_for(f"k{i}", fractions, 7, ["train", "val"]) for i in range(500)}
    assert picks == {"train", "val"}
    inbox = tmp_path / "fb"
    ingest({"classes": CLASSES, "feedback": {"inbox": str(inbox), "label_conf": 0.5}},
           export_zip([(f"v{i}", "ppe.a", "wrong") for i in range(30)]), None)
    approve({"classes": CLASSES, "feedback": {"inbox": str(inbox)}}, [f"fb_v{i}" for i in range(30)])
    cfg = {"classes": CLASSES, "sources": {"feedback": {"format": "yolo", "path": str(inbox / "reviewed"), "splits": {"train": "."}, "names_from": "classes.txt",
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
    out = cycle(cfg, steps, promote_it=True)
    assert calls[0] == "ingest" and calls[1] == "prepare" and calls[2] == ("train", str(tmp_path / "active" / "checkpoint.pt")) and calls[3] == "export"
    assert out["decision"]["promoted"] and out["warm_start"]
    assert (tmp_path / "active" / "checkpoint.pt").read_text() == "w"       # the live checkpoint is now the new one


def test_default_cycle_never_swaps_and_promote_needs_the_flag(tmp_path):
    cfg = reg_cfg(tmp_path)
    make_model(cfg["registry"]["active_dir"], "old")
    steps = {"prepare": lambda: {}, "train": lambda w: str(tmp_path / "x.pt"), "evaluate": lambda d: report(a=0.9 if "cand" in d else 0.2),
             "export": lambda ck: make_model(cfg["export"]["out_dir"], "new")}
    (tmp_path / "x.pt").write_text("w")
    out = cycle(cfg, steps)
    assert out["decision"]["would_promote"] and (tmp_path / "active" / "model.onnx").read_text() == "old"
    assert "promoted" not in out["decision"]
    out = cycle(cfg, steps, promote_it=True)
    assert out["decision"]["promoted"] and (tmp_path / "active" / "model.onnx").read_text() == "new"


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


CRIT = {**RULES_REG, "critical_classes": ["person"], "critical_min_boxes": 30, "critical_min_recall": 0.6, "critical_max_false_alarms_per_image": 0.2}


def with_holdout(rep, n_gt=50, recall=0.8, fa=0.05):
    rep["holdout"] = {"person": {"n_gt": n_gt, "recall": recall, "precision": 0.9, "false_alarms_per_image": fa}}
    return rep


def test_a_better_model_still_needs_the_critical_holdout():
    new = report(a=0.7)
    ok, why, _ = registry.compare(report(a=0.5), new, CRIT)
    assert not ok and "no site holdout" in why
    assert registry.compare(report(a=0.5), with_holdout(new), CRIT)[0]


def test_underrepresented_critical_class_blocks_instead_of_being_skipped():
    ok, why, _ = registry.compare(report(a=0.5), with_holdout(report(a=0.9), n_gt=5), CRIT)
    assert not ok and "5 holdout boxes" in why


def test_low_recall_or_many_false_alarms_on_the_holdout_block_the_swap():
    assert "recall" in registry.compare(report(a=0.5), with_holdout(report(a=0.9), recall=0.4), CRIT)[1]
    assert "false alarms" in registry.compare(report(a=0.5), with_holdout(report(a=0.9), fa=0.5), CRIT)[1]


def test_first_model_is_not_installed_without_the_critical_holdout(tmp_path):
    cfg = reg_cfg(tmp_path)
    cfg["registry"].update(CRIT)
    make_model(cfg["export"]["out_dir"], "new")
    out = registry.promote(cfg, lambda d: report(a=0.9))
    assert not out["promoted"] and not os.path.exists(tmp_path / "active" / "model.onnx")


class FakeDetector:
    def detect(self, img, conf=0.0):
        return [{"label": "person", "box": [5, 5, 20, 30], "score": 0.9}]


def test_holdout_report_counts_recall_and_false_alarms_per_image(tmp_path):
    from shawaf_train.holdout import holdout_report
    root = tmp_path / "hold"
    (root / "images").mkdir(parents=True)
    (root / "labels").mkdir()
    for i in range(4):
        cv2.imwrite(str(root / "images" / f"{i}.jpg"), np.full((60, 80, 3), 50, np.uint8))
        # images 0 and 1 hold the person the detector finds, images 2 and 3 are empty: two false alarms
        (root / "labels" / f"{i}.txt").write_text("0 0.1875 0.333333 0.25 0.5" if i < 2 else "")
    cfg = {"classes": ["person"], "evaluate": {"holdout_dir": str(root), "conf": 0.25, "match_iou": 0.5}}
    h = holdout_report(FakeDetector(), cfg)["person"]
    assert h["n_gt"] == 2 and h["recall"] == 1.0 and h["false_alarms_per_image"] == 0.5
    assert holdout_report(FakeDetector(), {**cfg, "evaluate": {**cfg["evaluate"], "holdout_dir": str(tmp_path / "none")}}) == {}


def raw_zip(items, files):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name, data in files.items():
            z.writestr(name, data)
        z.writestr("manifest.json", json.dumps({"items": items}))
    return buf.getvalue()


def test_a_hostile_export_cannot_write_outside_the_inbox_or_break_the_run(tmp_path):
    cfg = feedback_cfg(tmp_path)
    good = {"violation_id": "ok1", "type": "ppe", "verdict": "wrong", "image": "images/a.jpg"}
    items = [good,
             {**good, "violation_id": "../../evil"},
             {**good, "violation_id": "ok2", "verdict": "maybe"},
             {**good, "violation_id": "ok3", "image": "images/missing.jpg"},
             {"violation_id": "ok4"},
             {**good, "violation_id": "ok5", "image": "images/junk.jpg"}]
    out = ingest(cfg, raw_zip(items, {"images/a.jpg": jpeg(), "images/junk.jpg": b"not an image"}), None)
    assert out["wrong"] == 1 and out["skipped_malformed"] == 4 and out["skipped_unreadable"] == 1
    assert sorted(os.listdir(tmp_path / "inbox" / "to_label" / "images")) == ["fb_ok1.jpg"]
    assert not (tmp_path / "evil").exists() and not (tmp_path.parent / "evil").exists()


def test_oversized_frames_are_refused(tmp_path):
    cfg = feedback_cfg(tmp_path)
    cfg["feedback"]["max_image_bytes"] = 100
    out = ingest(cfg, export_zip([("v1", "ppe", "wrong")]), None)
    assert out["skipped_malformed"] == 1 and out["wrong"] == 0


def test_reingesting_never_overwrites_fixed_boxes(tmp_path):
    cfg = feedback_cfg(tmp_path)
    blob = export_zip([("v1", "ppe", "wrong")])
    ingest(cfg, blob, None)
    label = tmp_path / "inbox" / "to_label" / "labels" / "fb_v1.txt"
    label.write_text("0 0.5 0.5 0.2 0.2")                 # a person fixed the boxes
    assert ingest(cfg, blob, None)["skipped_already_seen"] == 1 and label.read_text() == "0 0.5 0.5 0.2 0.2"
    approve(cfg, ["fb_v1"])
    assert ingest(cfg, blob, None)["skipped_already_seen"] == 1       # approved frames are not re-queued either


def test_approve_refuses_names_that_are_paths(tmp_path):
    cfg = feedback_cfg(tmp_path)
    ingest(cfg, export_zip([("v1", "ppe", "wrong")]), None)
    (tmp_path / "secret.jpg").write_bytes(b"x")
    assert approve(cfg, ["../../secret", "../to_label/images/fb_v1"])["approved"] == []
    assert (tmp_path / "secret.jpg").exists()


def test_boxes_outside_the_frame_are_clamped_and_empty_ones_dropped(tmp_path):
    from shawaf_train.feedback import _yolo_lines
    lines = _yolo_lines([{"label": "person", "box": [-10, -10, 50, 50], "score": 1}, {"label": "person", "box": [200, 200, 5, 5], "score": 1}], CLASSES, (80, 60))
    assert len(lines) == 1 and float(lines[0].split()[1]) == pytest.approx(0.25)


def test_a_holdout_that_overlaps_the_training_data_blocks_promotion(tmp_path):
    from shawaf_train.holdout import leaked_images
    ds, hold = tmp_path / "ds", tmp_path / "hold"
    for d in (ds / "train" / "images", hold / "images"):
        d.mkdir(parents=True)
    rng = np.random.RandomState(1)
    a, b = rng.randint(0, 255, (60, 80, 3), np.uint8), rng.randint(0, 255, (60, 80, 3), np.uint8)
    cv2.imwrite(str(ds / "train" / "images" / "a.png"), a)
    cv2.imwrite(str(hold / "images" / "a.png"), a)
    cv2.imwrite(str(hold / "images" / "b.png"), b)
    assert leaked_images(str(hold), str(ds)) == 1
    rep = with_holdout(report(a=0.9))
    rep["holdout_leaked_images"] = 1
    ok, why, _ = registry.compare(report(a=0.5), rep, CRIT)
    assert not ok and "also appear in the training data" in why


def stat(recall, fa, n=50):
    return {"person": {"n_gt": n, "recall": recall, "precision": 0.9, "false_alarms_per_image": fa}}


SWEEP_RULES = {**CRIT, "critical_min_recall_by_class": {"person": 0.88}}


def test_operating_conf_is_the_lowest_one_that_meets_recall_and_false_alarms():
    sweep = {"0.25": stat(0.92, 0.32), "0.35": stat(0.90, 0.24), "0.40": stat(0.89, 0.18), "0.50": stat(0.887, 0.10), "0.60": stat(0.80, 0.05)}
    conf, stats = registry.pick_operating_conf(sweep, SWEEP_RULES)
    assert conf == 0.40 and stats["person"]["false_alarms_per_image"] == 0.18


def test_no_operating_conf_when_recall_floor_and_false_alarm_limit_cannot_both_hold():
    sweep = {"0.25": stat(0.92, 0.32), "0.50": stat(0.86, 0.10)}
    assert registry.pick_operating_conf(sweep, SWEEP_RULES) is None
    assert registry.pick_operating_conf({"0.30": stat(0.95, 0.01, n=5)}, SWEEP_RULES) is None      # too few boxes


def test_person_recall_floor_is_per_class():
    cand = with_holdout(report(a=0.9), recall=0.85)
    assert "recall" in registry.compare(report(a=0.5), cand, SWEEP_RULES)[1]


def test_candidate_must_not_be_worse_than_the_live_model_at_the_same_operating_conf():
    live = with_holdout(report(a=0.5), recall=0.92, fa=0.10)
    live["holdout_sweep"] = {"0.40": stat(0.92, 0.10)}
    worse = with_holdout(report(a=0.9), recall=0.90, fa=0.12)
    worse.update({"operating_conf": 0.40, "holdout_sweep": {"0.40": stat(0.90, 0.12)}})
    ok, why, _ = registry.compare(live, worse, SWEEP_RULES)
    assert not ok and "live model" in why
    better = with_holdout(report(a=0.9), recall=0.93, fa=0.09)
    better.update({"operating_conf": 0.40, "holdout_sweep": {"0.40": stat(0.93, 0.09)}})
    assert registry.compare(live, better, SWEEP_RULES)[0]


def test_missing_latency_blocks_the_swap_instead_of_skipping_the_speed_gate():
    live = with_holdout(report(a=0.5), recall=0.92, fa=0.10)
    live["holdout_sweep"] = {"0.40": stat(0.92, 0.10)}
    cand = with_holdout(report(a=0.9), recall=0.93, fa=0.09)
    cand.update({"operating_conf": 0.40, "holdout_sweep": {"0.40": stat(0.93, 0.09)}})
    del cand["speed_cpu"]
    ok, why, _ = registry.compare(live, cand, SWEEP_RULES)
    assert not ok and "latency" in why


def test_missing_sweep_entry_at_the_operating_conf_blocks_the_swap():
    live = with_holdout(report(a=0.5), recall=0.92, fa=0.10)   # no holdout_sweep at all
    cand = with_holdout(report(a=0.9), recall=0.93, fa=0.09)
    cand.update({"operating_conf": 0.40, "holdout_sweep": {"0.40": stat(0.93, 0.09)}})
    ok, why, _ = registry.compare(live, cand, SWEEP_RULES)
    assert not ok and "sweep" in why
