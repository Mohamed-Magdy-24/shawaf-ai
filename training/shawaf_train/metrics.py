"""Detection metrics: per-class AP at IoU 0.5 and 0.5:0.95, precision and recall at an operating point."""
from typing import Dict, List, Sequence, Tuple

import numpy as np

Box = Sequence[float]  # x1, y1, x2, y2


def iou(a: Box, b: Box) -> float:
    iw = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    ih = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = iw * ih
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def average_precision(tp: np.ndarray, n_gt: int) -> float:
    """tp: 1/0 per detection, already sorted by falling score. Area under the interpolated precision-recall curve."""
    if n_gt == 0:
        return float("nan")
    if len(tp) == 0:
        return 0.0
    ctp = np.cumsum(tp)
    cfp = np.cumsum(1 - tp)
    recall = ctp / n_gt
    precision = ctp / np.maximum(ctp + cfp, 1e-9)
    mrec = np.concatenate([[0.0], recall, [1.0]])
    mpre = np.concatenate([[1.0], precision, [0.0]])
    mpre = np.flip(np.maximum.accumulate(np.flip(mpre)))
    idx = np.where(mrec[1:] != mrec[:-1])[0]
    return float(np.sum((mrec[idx + 1] - mrec[idx]) * mpre[idx + 1]))


def match(dets: List[Tuple[float, Box]], gts: List[Box], thr: float) -> List[int]:
    """Greedy matching in falling score order. Returns 1 for a detection that hits a free ground-truth box."""
    taken = [False] * len(gts)
    flags = []
    for _, d in sorted(dets, key=lambda t: -t[0]):
        best, best_i = thr, -1
        for i, g in enumerate(gts):
            if not taken[i]:
                v = iou(d, g)
                if v >= best:
                    best, best_i = v, i
        if best_i >= 0:
            taken[best_i] = True
        flags.append(1 if best_i >= 0 else 0)
    return flags


def evaluate_class(per_image: List[Tuple[List[Tuple[float, Box]], List[Box]]], conf: float, iou_op: float) -> Dict[str, float]:
    """per_image: for one class, [(detections with score, ground-truth boxes)] per image."""
    n_gt = sum(len(g) for _, g in per_image)
    thresholds = np.arange(0.5, 0.96, 0.05)
    aps = []
    ap50 = float("nan")
    for t in thresholds:
        flags, scores = [], []
        for dets, gts in per_image:
            f = match(dets, gts, float(t))
            ordered = sorted(dets, key=lambda d: -d[0])
            flags += f
            scores += [d[0] for d in ordered]
        order = np.argsort(-np.array(scores), kind="stable") if scores else []
        tp = np.array(flags)[order] if scores else np.array([])
        ap = average_precision(tp, n_gt)
        aps.append(ap)
        if abs(t - 0.5) < 1e-9:
            ap50 = ap
    tp_n = fp_n = 0
    for dets, gts in per_image:
        kept = [d for d in dets if d[0] >= conf]
        f = match(kept, gts, iou_op)
        tp_n += sum(f)
        fp_n += len(f) - sum(f)
    return {
        "n_gt": n_gt, "ap50": ap50, "ap50_95": float(np.mean(aps)) if n_gt else float("nan"),
        "precision": tp_n / (tp_n + fp_n) if tp_n + fp_n else float("nan"),
        "recall": tp_n / n_gt if n_gt else float("nan"),
        "false_alarms": fp_n, "images": len(per_image),
    }
