"""Minimal IoU tracker: gives each detected person a stable id across sampled frames.

Greedy highest-IoU matching, no appearance model. Ids are per camera pipeline and restart
with the pipeline. It does not know who a person is, only that two boxes are likely the
same body. Short occlusions (up to max_missed samples) keep the id; anything longer gets
a new id.
"""
from typing import Dict, List, Tuple


def iou(a: Tuple[float, float, float, float], b: Tuple[float, float, float, float]) -> float:
    ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
    ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    if inter <= 0:
        return 0.0
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    union = area_a + area_b - inter
    return inter / union if union > 0 else 0.0


class IoUTracker:
    def __init__(self, iou_threshold: float = 0.3, max_missed: int = 3):
        self.iou_threshold = iou_threshold
        self.max_missed = max_missed
        self._next_id = 1
        self._tracks: Dict[int, dict] = {}

    def update(self, detections: List) -> List:
        """Sets .track_id on each detection (mutates and returns the same list)."""
        pairs = []
        for tid, t in self._tracks.items():
            for i, d in enumerate(detections):
                score = iou(t["box"], (d.x1, d.y1, d.x2, d.y2))
                if score >= self.iou_threshold:
                    pairs.append((score, tid, i))
        pairs.sort(reverse=True)
        used_t, used_d = set(), set()
        for score, tid, i in pairs:
            if tid in used_t or i in used_d:
                continue
            used_t.add(tid)
            used_d.add(i)
            d = detections[i]
            d.track_id = tid
            self._tracks[tid] = {"box": (d.x1, d.y1, d.x2, d.y2), "missed": 0}
        for tid in list(self._tracks):
            if tid in used_t:
                continue
            self._tracks[tid]["missed"] += 1
            if self._tracks[tid]["missed"] > self.max_missed:
                del self._tracks[tid]
        for i, d in enumerate(detections):
            if i in used_d:
                continue
            tid = self._next_id
            self._next_id += 1
            d.track_id = tid
            self._tracks[tid] = {"box": (d.x1, d.y1, d.x2, d.y2), "missed": 0}
        return detections
