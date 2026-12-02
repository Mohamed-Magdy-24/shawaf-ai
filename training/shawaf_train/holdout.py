"""Scores a detector on folders of labelled frames: the frozen test split and the site holdout.

Kept apart from evaluate.py so it needs no model runtime (torch, onnx), which keeps it testable in CI.
"""
import os
from typing import Dict, List

import cv2
import numpy as np

from shawaf_train.imaging import IMAGE_EXT, read_labels
from shawaf_train.metrics import evaluate_class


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


def conf_key(conf: float) -> str:
    return f"{conf:.2f}"


def holdout_sweep(det, cfg: Dict, root=None, normalized: bool = True) -> Dict[str, Dict]:
    """Recall and false alarms per image on a folder the model never trains on, at each confidence in
    evaluate.holdout_conf_sweep (default: the evaluate.conf only). Empty when the folder is not configured.
    root overrides evaluate.holdout_dir: the calibration split is scored through the same code with normalized=False,
    since the prepared dataset stores boxes in pixels. Returns {conf: {class: {n_gt, recall, precision, false_alarms_per_image}}}."""
    ev, classes = cfg["evaluate"], cfg["classes"]
    root = ev.get("holdout_dir", "") if root is None else root
    if not root or not os.path.isdir(os.path.join(root, "images")):
        return {}
    per_class, _ = score_folder(det, root, classes, normalized=normalized)
    out: Dict[str, Dict] = {}
    for conf in ev.get("holdout_conf_sweep") or [ev["conf"]]:
        out[conf_key(conf)] = {}
        for c in classes:
            s = evaluate_class(per_class[c], conf, ev["match_iou"])
            out[conf_key(conf)][c] = {"n_gt": s["n_gt"], "recall": s["recall"], "precision": s["precision"],
                                      "false_alarms_per_image": s["false_alarms"] / s["images"] if s["images"] else float("nan")}
    return out


def holdout_report(det, cfg: Dict) -> Dict:
    """The holdout at evaluate.conf only."""
    sweep = holdout_sweep(det, {**cfg, "evaluate": {**cfg["evaluate"], "holdout_conf_sweep": [cfg["evaluate"]["conf"]]}})
    return sweep.get(conf_key(cfg["evaluate"]["conf"]), {})


def _dhash(img: np.ndarray) -> int:
    g = cv2.resize(cv2.cvtColor(img, cv2.COLOR_BGR2GRAY), (9, 8), interpolation=cv2.INTER_AREA)
    bits = (g[:, 1:] > g[:, :-1]).flatten()
    return int("".join("1" if b else "0" for b in bits), 2)


def leaked_images(holdout_root: str, dataset_dir: str) -> int:
    """How many holdout frames also appear (same 64-bit difference hash) in the train, val or test split.
    A holdout that the model has seen proves nothing, so any leak blocks promotion."""
    seen = set()
    for split in ("train", "val", "test"):
        d = os.path.join(dataset_dir, split, "images")
        for fn in sorted(os.listdir(d)) if os.path.isdir(d) else []:
            img = cv2.imread(os.path.join(d, fn))
            if img is not None:
                seen.add(_dhash(img))
    count = 0
    for fn in sorted(os.listdir(os.path.join(holdout_root, "images"))):
        img = cv2.imread(os.path.join(holdout_root, "images", fn))
        if fn.lower().endswith(IMAGE_EXT) and img is not None and _dhash(img) in seen:
            count += 1
    return count
