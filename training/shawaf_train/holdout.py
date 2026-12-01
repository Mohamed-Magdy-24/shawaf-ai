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
