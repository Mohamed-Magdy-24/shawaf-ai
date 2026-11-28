"""Optional pretrained detectors, loaded only when their files are on disk (SHAWAF_MODELS_DIR, default ./models).

Nothing here is bundled in git: scripts/fetch_models.py downloads each file and checks its SHA-256.
A rule that needs a model stays off (and the app says so) until the model's files are there.

PPE (helmet and vest): ppe-rfdetr-small by Infra Intelligence, Apache-2.0 (see docs/third_party/ppe-rfdetr-small.md).
The detector finds person, head and vest; a second small model decides whether a head wears a hard hat; the rule that
turns boxes into "helmet on/off, vest on/off" per person follows the model authors' published post-processing.
Their own test, 128 workers: helmet-off found 85.7% of the time (their target was 90%).
Hats, hoods and scarves are the main mistake, so a result is a lead for a person to look at, never a verdict.
"""
import logging
import os
from typing import Dict, List, Optional, Tuple

import numpy as np

from worker.tuning import tunable

logger = logging.getLogger(__name__)

MODELS_DIR_ENV = "SHAWAF_MODELS_DIR"
PPE_DIR = "ppe-rfdetr-small"
PPE_DET, PPE_HEAD = "ppe_rfdetr_small_v1.onnx", "ppe_head_cls_v1.onnx"

SIZE = 512
CLASSES = ["person", "head", "vest"]
DETECT_FLOOR, PERSON_THR, PART_THR, HELMET_THR, MIN_H = 0.05, 0.4, 0.3, 0.5, 64
MERGE_IOU, CROP_MARGIN, CROP = 0.5, 0.15, 224

VEHICLE_LABELS = {"car", "truck", "bus", "motorcycle"}  # COCO classes; forklifts and cranes have no class of their own

Box = Tuple[float, float, float, float]  # x, y, w, h in pixels


def models_dir() -> str:
    return os.getenv(MODELS_DIR_ENV, "").strip() or os.path.join(os.getcwd(), "models")


def _iou(a, b) -> float:
    iw = max(0.0, min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0]))
    ih = max(0.0, min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1]))
    i = iw * ih
    return i / (a[2] * a[3] + b[2] * b[3] - i + 1e-9)


def _center(b):
    return b[0] + b[2] / 2, b[1] + b[3] / 2


def _inside(pt, box, top=0.0, bottom=1.0, pad=0.1) -> bool:
    x, y, w, h = box
    return x - pad * w <= pt[0] <= x + (1 + pad) * w and y + top * h - pad * h <= pt[1] <= y + bottom * h


def merge_heads(dets: List[dict]) -> List[dict]:
    heads = sorted([d for d in dets if d["label"] == "head"], key=lambda d: -d["score"])
    keep: List[dict] = []
    for d in heads:
        if all(_iou(d["box"], k["box"]) <= MERGE_IOU for k in keep):
            keep.append(d)
    return [d for d in dets if d["label"] != "head"] + keep


def fallback_heads(dets: List[dict]) -> List[dict]:
    heads = [d for d in dets if d["label"] == "head" and d["score"] >= PART_THR]
    add = []
    for p in dets:
        if p["label"] != "person" or p["score"] < PERSON_THR or p["box"][3] < MIN_H:
            continue
        if any(_inside(_center(h["box"]), p["box"], 0.0, 0.35) for h in heads):
            continue
        x, y, w, h = p["box"]
        s = min(w * 0.7, h * 0.2)
        add.append({"label": "head", "box": [x + w / 2 - s / 2, y, s, s], "score": PART_THR, "fallback": True})
    return add


def assign_ppe(dets: List[dict], helmet_thr: float = HELMET_THR) -> List[dict]:
    """One result per person: helmet and vest are "on", "off" or "unknown". "off" needs a clear look at that body part."""
    persons = [d for d in dets if d["label"] == "person"]
    parts = [d for d in dets if d["label"] != "person" and d["score"] >= PART_THR]
    used = set()
    out = []
    for p in sorted(persons, key=lambda d: -d["box"][3]):
        heads = [(i, d) for i, d in enumerate(parts) if d["label"] == "head" and i not in used
                 and _inside(_center(d["box"]), p["box"], 0.0, 0.35)]
        vests = [(i, d) for i, d in enumerate(parts) if d["label"] == "vest" and i not in used
                 and _inside(_center(d["box"]), p["box"], 0.15, 0.75)]
        r = {"box": p["box"], "score": p["score"], "helmet": "unknown", "vest": "unknown"}
        if heads:
            i, d = max(heads, key=lambda t: t[1]["score"])
            used.add(i)
            r["helmet"] = "on" if d.get("p_helmet", 0.0) >= helmet_thr else "off"
        if vests:
            i, d = max(vests, key=lambda t: t[1]["score"])
            used.add(i)
            r["vest"] = "on"
        elif p["box"][3] >= MIN_H and heads:
            r["vest"] = "off"
        out.append(r)
    return out


class PpeModel:
    """Finds each person and says whether the helmet and the vest are on, off or cannot be told."""

    def __init__(self, directory: str):
        import onnxruntime as ort  # imported here so a worker without the file never needs it
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = int(tunable("PPE_THREADS", 2))
        prov = ["CUDAExecutionProvider", "CPUExecutionProvider"] if "CUDAExecutionProvider" in ort.get_available_providers() else ["CPUExecutionProvider"]
        self.det = ort.InferenceSession(os.path.join(directory, PPE_DET), sess_options=opts, providers=prov)
        self.head = ort.InferenceSession(os.path.join(directory, PPE_HEAD), sess_options=opts, providers=prov)
        self.helmet_thr = tunable("PPE_HELMET_THR", HELMET_THR)

    def _detect(self, rgb: np.ndarray) -> List[dict]:
        import cv2
        h, w = rgb.shape[:2]
        x = cv2.resize(rgb, (SIZE, SIZE), interpolation=cv2.INTER_LINEAR).astype(np.float32).transpose(2, 0, 1)[None]
        rows = self.det.run(["dets6"], {"image": x})[0][0]
        rows = rows[rows[:, 4] >= DETECT_FLOOR]
        rows = rows[np.argsort(-rows[:, 4], kind="stable")]
        return [{"label": CLASSES[int(round(c))], "box": [float(x1 * w), float(y1 * h), float((x2 - x1) * w), float((y2 - y1) * h)],
                 "score": float(s)} for x1, y1, x2, y2, s, c in rows]

    @staticmethod
    def _crop(rgb: np.ndarray, box) -> np.ndarray:
        import cv2
        x, y, w, h = box
        s = max(w, h) * (1 + 2 * CROP_MARGIN)
        cx, cy = x + w / 2, y + h / 2
        x0, y0, x1, y1 = int(cx - s / 2), int(cy - s / 2), int(cx + s / 2), int(cy + s / 2)
        side = max(x1 - x0, 1)
        canvas = np.zeros((max(y1 - y0, 1), side, 3), np.uint8)
        H, W = rgb.shape[:2]
        sx0, sy0, sx1, sy1 = max(x0, 0), max(y0, 0), min(x1, W), min(y1, H)
        if sx1 > sx0 and sy1 > sy0:
            canvas[sy0 - y0:sy1 - y0, sx0 - x0:sx1 - x0] = rgb[sy0:sy1, sx0:sx1]
        return cv2.resize(canvas, (CROP, CROP))

    def workers(self, frame_bgr: np.ndarray) -> List[dict]:
        rgb = np.ascontiguousarray(frame_bgr[:, :, ::-1])
        dets = merge_heads(self._detect(rgb))
        dets = dets + fallback_heads(dets)
        heads = [d for d in dets if d["label"] == "head" and d["score"] >= PART_THR]
        for k in range(0, len(heads), 16):
            batch = heads[k:k + 16]
            crops = np.stack([self._crop(rgb, d["box"]).astype(np.float32) for d in batch]).transpose(0, 3, 1, 2)
            for d, p in zip(batch, self.head.run(["p_helmet"], {"image": crops})[0]):
                d["p_helmet"] = float(p)
        used = [d for d in dets if d["label"] != "person" or d["score"] >= PERSON_THR]
        return assign_ppe(used, self.helmet_thr)


class PpeSignalMonitor:
    """Turns repeated "helmet off" or "vest off" looks into one signal. Needs `confirm` samples in a row, then rests."""

    def __init__(self, confirm: int = int(tunable("PPE_CONFIRM_SAMPLES", 3)), cooldown_sec: float = tunable("PPE_COOLDOWN_SEC", 120.0)):
        self.confirm, self.cooldown = confirm, cooldown_sec
        self._streak = 0
        self._last = -1e9

    def update(self, now: float, workers: List[dict]) -> Optional[str]:
        """Returns "helmet", "vest" or "both" when a signal should be raised, else None."""
        helmet = any(w["helmet"] == "off" for w in workers)
        vest = any(w["vest"] == "off" for w in workers)
        if not (helmet or vest):
            self._streak = 0
            return None
        self._streak += 1
        if self._streak >= self.confirm and now - self._last >= self.cooldown:
            self._last = now
            self._streak = 0
            return "both" if helmet and vest else ("helmet" if helmet else "vest")
        return None


class ExtraModels:
    def __init__(self, ppe: Optional[PpeModel] = None, factory=None):
        self.ppe = ppe
        self.factory = factory   # worker.factory_model.FactoryDetector, trained by training/

    def capabilities(self, coco_vehicles: bool) -> List[str]:
        caps = []
        if self.ppe is not None:
            caps.append("ppe_zone")
        if self.factory is not None:
            from worker.factory_rules import capabilities as factory_caps
            caps += [k for k in factory_caps(self.factory) if k not in caps]
        if coco_vehicles:
            caps.append("near_miss")
        return caps


def load_extra_models(directory: Optional[str] = None) -> ExtraModels:
    d = directory or models_dir()
    ppe = None
    ppe_dir = os.path.join(d, PPE_DIR)
    if os.path.isfile(os.path.join(ppe_dir, PPE_DET)) and os.path.isfile(os.path.join(ppe_dir, PPE_HEAD)):
        try:
            ppe = PpeModel(ppe_dir)
            logger.info("PPE model loaded from %s", ppe_dir)
        except Exception as e:  # a broken file must not stop the camera
            logger.error("PPE model found but could not be loaded: %s", e)
    from worker.factory_model import load_factory_detector
    return ExtraModels(ppe, load_factory_detector(d))
