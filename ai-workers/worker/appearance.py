"""Appearance embeddings for linking one person between cameras (not face recognition).

A port (AppearanceEmbedder) with three adapters: clothing colour (no model file), an ONNX person
re-identification network, and the two fused. Identity code only sees the port, so a bigger model
(for a GPU server) is a file and an environment variable, not a code change.

None of these read a face. They describe the whole body crop (clothes, build, colour) and are only
good for "is this the same person I saw a moment ago", inside a time window set in Settings.
"""
import logging
import os
from abc import ABC, abstractmethod
from typing import Optional

import numpy as np

logger = logging.getLogger(__name__)


def _unit(v: np.ndarray) -> np.ndarray:
    v = np.asarray(v, dtype=np.float32)
    n = float(np.linalg.norm(v))
    return v / n if n > 0 else v


class AppearanceEmbedder(ABC):
    """Maps a BGR person crop to a unit vector. Similar people score near 1 by dot product."""

    name = "base"
    #: Dot-product score above which two crops count as the same person. Calibrated per adapter.
    default_threshold = 0.8

    @abstractmethod
    def embed(self, crop_bgr: np.ndarray) -> np.ndarray: ...


class ColourEmbedder(AppearanceEmbedder):
    """Hue/saturation histograms of upper and lower body. Cheap, needs no model file."""

    name = "colour"
    default_threshold = 0.8

    def embed(self, crop_bgr: np.ndarray) -> np.ndarray:
        import cv2
        h, w = crop_bgr.shape[:2]
        if h < 8 or w < 4:
            return np.zeros(64, np.float32)
        hsv = cv2.cvtColor(crop_bgr[:, int(w * 0.15):int(w * 0.85)], cv2.COLOR_BGR2HSV)
        parts = []
        for a, b in ((0.15, 0.5), (0.5, 0.95)):
            roi = hsv[int(h * a):int(h * b)]
            hist = cv2.calcHist([roi], [0, 1], None, [8, 4], [0, 180, 0, 256]).flatten().astype(np.float32)
            parts.append(hist / (hist.sum() + 1e-6))
        return _unit(np.concatenate(parts))


class OnnxReidEmbedder(AppearanceEmbedder):
    """A person re-identification network in ONNX (input 1x3x256x128, ImageNet normalisation).
    Runs on the CPU provider unless CUDA is available, then uses it."""

    name = "onnx-reid"
    default_threshold = 0.6
    _MEAN = np.array([0.485, 0.456, 0.406], np.float32)
    _STD = np.array([0.229, 0.224, 0.225], np.float32)

    def __init__(self, model_path: str) -> None:
        import onnxruntime as ort
        providers = ["CUDAExecutionProvider"] if "CUDAExecutionProvider" in ort.get_available_providers() else []
        providers.append("CPUExecutionProvider")
        self._session = ort.InferenceSession(model_path, providers=providers)
        inp = self._session.get_inputs()[0]
        self._input = inp.name
        self._h, self._w = (int(inp.shape[2]), int(inp.shape[3])) if isinstance(inp.shape[2], int) else (256, 128)
        self.model_path = model_path

    def embed(self, crop_bgr: np.ndarray) -> np.ndarray:
        import cv2
        if crop_bgr.shape[0] < 8 or crop_bgr.shape[1] < 4:
            return np.zeros(1, np.float32)
        rgb = cv2.cvtColor(cv2.resize(crop_bgr, (self._w, self._h)), cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        x = ((rgb - self._MEAN) / self._STD).transpose(2, 0, 1)[None]
        return _unit(self._session.run(None, {self._input: x})[0][0])


class FusedEmbedder(AppearanceEmbedder):
    """Concatenation scaled so the dot product is the average of the two adapters' scores."""

    name = "fused"
    default_threshold = 0.62

    def __init__(self, a: AppearanceEmbedder, b: AppearanceEmbedder) -> None:
        self._a, self._b = a, b

    def embed(self, crop_bgr: np.ndarray) -> np.ndarray:
        ea, eb = self._a.embed(crop_bgr), self._b.embed(crop_bgr)
        return np.concatenate([ea, eb]) * np.float32(np.sqrt(0.5))


def create_embedder(model_path: Optional[str] = None) -> AppearanceEmbedder:
    """The ONNX re-identification model when REID_MODEL_PATH points to one, fused with colour.
    A missing or unloadable file falls back to colour alone and says so in the log."""
    path = model_path if model_path is not None else os.getenv("REID_MODEL_PATH", "")
    colour = ColourEmbedder()
    if not path:
        return colour
    if not os.path.isfile(path):
        logger.warning("REID_MODEL_PATH %s does not exist; linking people by clothing colour only", path)
        return colour
    try:
        return FusedEmbedder(colour, OnnxReidEmbedder(path))
    except Exception as exc:  # a broken model must not stop the worker
        logger.warning("Could not load the re-identification model (%s); using clothing colour only", exc)
        return colour
