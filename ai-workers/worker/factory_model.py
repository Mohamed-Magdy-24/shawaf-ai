"""The factory violation detector trained by training/ (YOLOX-nano, Apache-2.0), loaded only when its files exist.

Files, under SHAWAF_MODELS_DIR/factory/: model.onnx and model.json (class names, input size, per-class status).
The class list comes from model.json, so a retrained model with other classes needs no code change.
Each class carries a status written by the evaluation: "good", "weak", "not_trained" or "untested". A rule that
needs a class that is not trained stays off.
"""
import json
import logging
import os
from typing import Dict, List, Optional, Tuple

import cv2
import numpy as np

from worker.tuning import tunable

logger = logging.getLogger(__name__)

FACTORY_DIR = "factory"
MODEL_FILE, META_FILE = "model.onnx", "model.json"
USABLE_STATUS = ("good", "weak")


class FactoryDetector:
    def __init__(self, directory: str, threads: Optional[int] = None):
        import onnxruntime as ort  # imported here so a worker without the file never needs it
        with open(os.path.join(directory, META_FILE), encoding="utf-8") as f:
            self.meta: Dict = json.load(f)
        self.classes: List[str] = self.meta["classes"]
        self.imgsz: int = int(self.meta["imgsz"])
        self.status: Dict[str, str] = self.meta.get("class_status", {})
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = int(threads if threads is not None else tunable("FACTORY_THREADS", 1))
        self.session = ort.InferenceSession(os.path.join(directory, MODEL_FILE), sess_options=opts, providers=["CPUExecutionProvider"])
        self.input_name = self.session.get_inputs()[0].name
        self.conf = float(tunable("FACTORY_CONF", self.meta.get("operating_conf", 0.35)))   # the model's measured operating point, else 0.35
        self.nms_iou = float(tunable("FACTORY_NMS_IOU", 0.45))

    def usable(self, cls: str) -> bool:
        return cls in self.classes and self.status.get(cls, "untested") in USABLE_STATUS

    def _letterbox(self, frame: np.ndarray) -> Tuple[np.ndarray, float]:
        h, w = frame.shape[:2]
        r = min(self.imgsz / h, self.imgsz / w)
        small = cv2.resize(frame, (int(w * r), int(h * r)), interpolation=cv2.INTER_LINEAR)
        canvas = np.full((self.imgsz, self.imgsz, 3), int(self.meta["input"]["letterbox_pad"]), np.uint8)
        canvas[:small.shape[0], :small.shape[1]] = small
        return canvas, r

    def detect(self, frame_bgr: np.ndarray, conf: Optional[float] = None) -> List[dict]:
        """Returns [{"label", "box": [x, y, w, h] in frame pixels, "score"}]."""
        thr = self.conf if conf is None else conf
        canvas, r = self._letterbox(frame_bgr)
        x = canvas.transpose(2, 0, 1)[None].astype(np.float32)
        out = self.session.run(None, {self.input_name: x})[0][0]
        scores = out[:, 5:] * out[:, 4:5]
        cls = scores.argmax(1)
        conf_v = scores.max(1)
        keep = conf_v >= thr
        out, cls, conf_v = out[keep], cls[keep], conf_v[keep]
        if len(out) == 0:
            return []
        boxes = np.stack([(out[:, 0] - out[:, 2] / 2) / r, (out[:, 1] - out[:, 3] / 2) / r, out[:, 2] / r, out[:, 3] / r], 1)
        # NMS per class: offset each class so boxes of other classes never suppress each other
        offset = cls[:, None] * (max(frame_bgr.shape[:2]) + 1.0)
        idx = cv2.dnn.NMSBoxes((boxes + np.concatenate([offset, offset, 0 * offset, 0 * offset], 1)).tolist(), conf_v.tolist(), thr, self.nms_iou)
        res = []
        for i in np.array(idx).reshape(-1):
            res.append({"label": self.classes[int(cls[i])], "box": [float(v) for v in boxes[i]], "score": float(conf_v[i])})
        return res


def load_factory_detector(models_dir: str) -> Optional[FactoryDetector]:
    d = os.path.join(models_dir, FACTORY_DIR)
    if not (os.path.isfile(os.path.join(d, MODEL_FILE)) and os.path.isfile(os.path.join(d, META_FILE))):
        return None
    try:
        det = FactoryDetector(d)
        logger.info("Factory model loaded from %s (%d classes)", d, len(det.classes))
        return det
    except Exception as e:  # a broken file must not stop the camera
        logger.error("Factory model found but could not be loaded: %s", e)
        return None
