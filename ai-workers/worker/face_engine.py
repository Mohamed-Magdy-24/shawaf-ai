"""Face detection (YuNet, MIT) and embedding (AuraFace, Apache-2.0) with a quality gate.

Weights are not in git. FACE_MODEL_DIR must hold yunet.onnx and auraface.onnx and each file
must match the sha256 pinned in FACE_MODEL_SHA256 ("yunet=<hex>,auraface=<hex>") so a swapped
file is refused. Without models the engine reports unavailable and identity stays off; the
worker keeps running and labels people "person".
"""
import hashlib
import os
from typing import List, Optional, Tuple

import cv2
import numpy as np

from worker.identity import IdentityConfig, face_quality_ok, normalise

_REF = np.array([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
                 [41.5493, 92.3655], [70.7299, 92.2041]], np.float32)


def _sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _pins() -> dict:
    out = {}
    for part in os.getenv("FACE_MODEL_SHA256", "").split(","):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k.strip()] = v.strip().lower()
    return out


class FaceResult:
    def __init__(self, box, score, sharpness, embedding, ok, reason):
        self.box, self.score, self.sharpness = box, score, sharpness
        self.embedding, self.ok, self.reason = embedding, ok, reason


class FaceEngine:
    def __init__(self, model_dir: Optional[str] = None, cfg: Optional[IdentityConfig] = None):
        self.cfg = cfg or IdentityConfig()
        self.available = False
        self.error = ""
        d = model_dir or os.getenv("FACE_MODEL_DIR", "")
        try:
            paths = {k: os.path.join(d, k + ".onnx") for k in ("yunet", "auraface")}
            for k, p in paths.items():
                if not os.path.isfile(p):
                    raise FileNotFoundError(k + ".onnx not found")
            pins = _pins()
            for k, p in paths.items():
                if k not in pins:
                    raise ValueError("no sha256 pin for " + k)
                if _sha256(p) != pins[k]:
                    raise ValueError(k + ".onnx does not match its pinned sha256")
            import onnxruntime as ort
            self._det = cv2.FaceDetectorYN.create(paths["yunet"], "", (320, 320), 0.6, 0.3, 5000)
            self._rec = ort.InferenceSession(paths["auraface"], providers=["CPUExecutionProvider"])
            self._in = self._rec.get_inputs()[0].name
            self.available = True
        except Exception as e:  # identity off, worker still runs
            self.error = str(e)

    def analyse(self, bgr: np.ndarray) -> List[FaceResult]:
        if not self.available or bgr is None or bgr.size == 0:
            return []
        h, w = bgr.shape[:2]
        self._det.setInputSize((w, h))
        _, faces = self._det.detect(bgr)
        out = []
        for f in ([] if faces is None else faces):
            x, y, fw, fh = [float(v) for v in f[:4]]
            score = float(f[14])
            x1, y1 = max(int(x), 0), max(int(y), 0)
            crop = bgr[y1:int(y + fh), x1:int(x + fw)]
            sharp = float(cv2.Laplacian(cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY), cv2.CV_64F).var()) if crop.size else 0.0
            ok, reason = face_quality_ok(self.cfg, fw, score, sharp)
            emb = self._embed(bgr, f) if ok else None
            out.append(FaceResult((x, y, x + fw, y + fh), score, sharp, emb, ok, reason))
        return out

    def _embed(self, bgr: np.ndarray, f) -> np.ndarray:
        lm = np.asarray(f[4:14], np.float32).reshape(5, 2)
        m, _ = cv2.estimateAffinePartial2D(lm, _REF, method=cv2.LMEDS)
        a = cv2.warpAffine(bgr, m, (112, 112))
        x = ((a[:, :, ::-1].astype(np.float32) - 127.5) / 127.5).transpose(2, 0, 1)[None]
        return normalise(self._rec.run(None, {self._in: x})[0][0])
