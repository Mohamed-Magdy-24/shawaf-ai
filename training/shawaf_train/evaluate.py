"""Scores an exported model on the held-out test split and times it on CPU.

    python -m shawaf_train.evaluate --config configs/factory_v1.yaml

It runs the same FactoryDetector class the worker runs in production, so the numbers describe what ships.
Writes eval_report.json and eval_report.md next to the model and stores each class's status in model.json:
good / weak / not_trained / not_enough_test_data.
"""
import argparse
import json
import os
import statistics
import sys
import time
from typing import Dict, List

import cv2
import numpy as np

from shawaf_train.config import load_config
from shawaf_train.imaging import IMAGE_EXT, read_labels
from shawaf_train.export import META_FILE
from shawaf_train.metrics import evaluate_class

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "ai-workers"))


def classify(stats: Dict, train_boxes: int, ev: Dict) -> str:
    if train_boxes == 0:
        return "not_trained"
    if stats["n_gt"] < ev["min_test_boxes"]:
        return "not_enough_test_data"
    g = ev["good"]
    ok = stats["ap50"] >= g["ap50"] and stats["recall"] >= g["recall"] and stats["precision"] >= g["precision"]
    return "good" if ok else "weak"


def cpu_ms(detector, frames: List, runs: int) -> Dict[str, float]:
    times = []
    for i in range(runs):
        t0 = time.perf_counter()
        detector.detect(frames[i % len(frames)])
        times.append((time.perf_counter() - t0) * 1000)
    times.sort()
    return {"median_ms": statistics.median(times), "p95_ms": times[min(len(times) - 1, int(len(times) * 0.95))], "runs": runs}


def score_folder(det, root: str, classes: List[str], normalized: bool = False) -> tuple:
    """Runs the detector over root/images and pairs each class's detections with its ground truth, image by image.
    normalized=True reads labels as standard YOLO (class cx cy w h, 0 to 1); otherwise as the prepared dataset (class x1 y1 x2 y2 in pixels)."""
    per_class = {c: [] for c in classes}
    frames: List = []
    for fn in sorted(os.listdir(os.path.join(root, "images"))):
        if not fn.lower().endswith(IMAGE_EXT):
            continue
        img = cv2.imread(os.path.join(root, "images", fn))
        gt = read_labels(os.path.join(root, "labels", os.path.splitext(fn)[0] + ".txt"))
        if normalized and len(gt):
            h, w = img.shape[:2]
            cx, cy, bw, bh = (gt[:, i] for i in (1, 2, 3, 4))
            gt = np.stack([gt[:, 0], (cx - bw / 2) * w, (cy - bh / 2) * h, (cx + bw / 2) * w, (cy + bh / 2) * h], axis=1)
        dets = det.detect(img, conf=0.01)
        if len(frames) < 20:
            frames.append(img)
        for ci, c in enumerate(classes):
            d = [(x["score"], (x["box"][0], x["box"][1], x["box"][0] + x["box"][2], x["box"][1] + x["box"][3])) for x in dets if x["label"] == c]
            g = [tuple(b[1:5]) for b in gt if int(b[0]) == ci]
            per_class[c].append((d, g))
    return per_class, frames


def holdout_report(det, cfg: Dict) -> Dict:
    """Recall and false alarms per image on a site the model never trains on. Empty when no holdout folder is configured."""
    ev, classes = cfg["evaluate"], cfg["classes"]
    root = ev.get("holdout_dir", "")
    if not root or not os.path.isdir(os.path.join(root, "images")):
        return {}
    per_class, _ = score_folder(det, root, classes, normalized=True)
    out = {}
    for c in classes:
        s = evaluate_class(per_class[c], ev["conf"], ev["match_iou"])
        out[c] = {"n_gt": s["n_gt"], "recall": s["recall"], "precision": s["precision"],
                  "false_alarms_per_image": s["false_alarms"] / s["images"] if s["images"] else float("nan")}
    return out


def evaluate(cfg: Dict, model_dir: str = "", write: bool = True) -> Dict:
    """Scores the model in model_dir (default: the freshly exported one) on the frozen test split.
    write=False scores a model without touching its files, which is how the registry compares two models."""
    from worker.factory_model import FactoryDetector
    ev, classes = cfg["evaluate"], cfg["classes"]
    out_dir = model_dir or cfg["export"]["out_dir"]
    det = FactoryDetector(out_dir, threads=ev["speed_threads"])
    root = os.path.join(cfg["data"]["work_dir"], "test")
    with open(os.path.join(cfg["data"]["work_dir"], "manifest.json"), encoding="utf-8") as f:
        manifest = json.load(f)
    per_class, frames = score_folder(det, root, classes)
    train_boxes = {c: manifest["boxes"]["train"][c] for c in classes}
    report = {"model": cfg["name"], "test_images": manifest["images"]["test"], "operating_point": {"conf": ev["conf"], "match_iou": ev["match_iou"]}, "classes": {}}
    for c in classes:
        s = evaluate_class(per_class[c], ev["conf"], ev["match_iou"])
        s["train_boxes"] = train_boxes[c]
        s["status"] = classify(s, train_boxes[c], ev)
        report["classes"][c] = s
    report["holdout"] = holdout_report(det, cfg)
    report["speed_cpu"] = {"threads": ev["speed_threads"], **cpu_ms(det, frames, ev["speed_runs"])} if frames else {}
    if not write:
        return report
    with open(os.path.join(out_dir, "eval_report.json"), "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)
    with open(os.path.join(out_dir, "eval_report.md"), "w", encoding="utf-8") as f:
        f.write(markdown(report))
    meta_path = os.path.join(out_dir, META_FILE)
    with open(meta_path, encoding="utf-8") as f:
        meta = json.load(f)
    meta["class_status"] = {c: v["status"] for c, v in report["classes"].items()}
    with open(meta_path, "w", encoding="utf-8") as f:
        json.dump(meta, f, indent=2)
    return report


def _fmt(v) -> str:
    return "-" if v != v else f"{v:.3f}"


def markdown(r: Dict) -> str:
    lines = [f"# Evaluation of {r['model']}", "", f"Held-out test images: {r['test_images']}. Operating point: score >= {r['operating_point']['conf']}, IoU >= {r['operating_point']['match_iou']}.", "",
             "| class | train boxes | test boxes | AP50 | AP50-95 | precision | recall | status |", "|---|---:|---:|---:|---:|---:|---:|---|"]
    for c, s in r["classes"].items():
        lines.append(f"| {c} | {s['train_boxes']} | {s['n_gt']} | {_fmt(s['ap50'])} | {_fmt(s['ap50_95'])} | {_fmt(s['precision'])} | {_fmt(s['recall'])} | {s['status']} |")
    sp = r.get("speed_cpu")
    if sp:
        lines += ["", f"CPU speed, {sp['threads']} thread(s), whole frame including resize and NMS: median {sp['median_ms']:.1f} ms, p95 {sp['p95_ms']:.1f} ms over {sp['runs']} runs."]
    return "\n".join(lines) + "\n"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    print(markdown(evaluate(load_config(ap.parse_args().config))))


if __name__ == "__main__":
    main()
