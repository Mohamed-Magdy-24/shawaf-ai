"""Face embedding: a port with pluggable adapters, like appearance.

Modelled on ``worker.appearance``: identity code only ever sees the
:class:`FaceEmbedder` port, so the face models are files and
configuration, never a code change. Two adapters ship:

- :class:`NullFaceEmbedder` — always unavailable, finds no faces. This
  is what runs whenever the face models are not installed, and it is
  the honest state of this repository today (see below).
- :class:`OnnxFaceEmbedder` — the ONNX slot. It wraps the existing
  ``worker.face_engine.FaceEngine`` (YuNet detection + AuraFace
  embedding) behind the port. The engine is imported lazily, so merely
  importing this module costs nothing and pulls in neither OpenCV nor
  onnxruntime.

**What is needed to activate the ONNX slot** (weights are NOT in git —
the no-biometrics guard keeps face weights and enrollment data out of
the repository, and none are present):

- ``yunet.onnx`` — YuNet face detector with 5 landmarks,
  ``face_detection_yunet_2023mar.onnx`` from the OpenCV Zoo (MIT,
  Copyright (c) 2020 Shiqi Yu), sha256
  ``8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4``.
- ``auraface.onnx`` — AuraFace v1 face embedding (512-d), the ONNX
  export ``imagent/auraface-onnx`` of ``fal/AuraFace-v1`` (Apache-2.0),
  sha256 ``d2c9d76203c75749d9fee70353eb7698894f751cd9b6f562752596c553222c01``.
- Both files placed in one directory, that directory in
  ``PERSONS_FACE_MODEL_DIR`` (or the engine's own ``FACE_MODEL_DIR``),
  and ``FACE_MODEL_SHA256="yunet=<hex>,auraface=<hex>"`` pinning both
  digests — the engine refuses a file whose digest does not match its
  pin, so a swapped weight file cannot silently change who matches.

Until those files exist, :func:`create_face_embedder` returns the null
adapter and says so in the log; person identification stays off and
violations keep their anonymous appearance-cluster behaviour. Nothing
in this package fabricates an embedding.
"""

import logging
import os
from abc import ABC, abstractmethod
from dataclasses import dataclass
from typing import List, Optional, Tuple

import numpy as np

from worker.persons.quality import FaceQuality, face_quality_ok

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class FaceCandidate:
    """One detected face: box, detector evidence, and its embedding.

    ``embedding`` is the L2-normalised face vector, or None when the
    recogniser did not produce one for this face (the ONNX engine only
    embeds faces that pass its own quality gate). ``box`` is
    ``(x1, y1, x2, y2)`` in image pixels.
    """

    box: Tuple[float, float, float, float]
    det_score: float
    sharpness: float
    embedding: Optional[np.ndarray] = None

    @property
    def width_px(self) -> float:
        return self.box[2] - self.box[0]

    @property
    def center(self) -> Tuple[float, float]:
        return ((self.box[0] + self.box[2]) / 2.0, (self.box[1] + self.box[3]) / 2.0)


class FaceEmbedder(ABC):
    """Maps an image to the faces in it. Similar faces score near 1."""

    name = "base"

    @property
    def available(self) -> bool:
        """True when this adapter can actually embed (models loaded)."""
        return False

    @abstractmethod
    def faces(self, image_bgr: np.ndarray) -> List[FaceCandidate]:
        """Every face detected in the image (possibly none)."""


class NullFaceEmbedder(FaceEmbedder):
    """No models installed: unavailable, finds nothing, embeds nothing."""

    name = "null"

    def faces(self, image_bgr: np.ndarray) -> List[FaceCandidate]:
        return []


class OnnxFaceEmbedder(FaceEmbedder):
    """YuNet + AuraFace behind the port, via ``worker.face_engine``.

    Construction never raises: when the model files are missing or a
    digest pin does not match, the engine reports itself unavailable
    (``engine.error`` says why) and this adapter behaves like the null
    one. The engine is built with an ``IdentityConfig`` carrying the
    persons quality gate, so the engine's internal gate and the gate
    the attributor applies are the same numbers.
    """

    name = "onnx-yunet-auraface"

    def __init__(self, model_dir: str = "", quality: Optional[FaceQuality] = None) -> None:
        self._engine = None
        self.error = ""
        try:
            from worker.face_engine import FaceEngine
            from worker.identity import IdentityConfig

            q = quality or FaceQuality()
            cfg = IdentityConfig(
                min_face_px=int(q.min_face_px),
                min_det_score=float(q.min_det_score),
                min_sharpness=float(q.min_sharpness),
            )
            self._engine = FaceEngine(model_dir or None, cfg)
            self.error = self._engine.error
        except Exception as exc:  # a broken model install must not stop the worker
            self.error = str(exc)

    @property
    def available(self) -> bool:
        return self._engine is not None and self._engine.available

    def faces(self, image_bgr: np.ndarray) -> List[FaceCandidate]:
        if not self.available or image_bgr is None or image_bgr.size == 0:
            return []
        out: List[FaceCandidate] = []
        for f in self._engine.analyse(image_bgr):
            out.append(
                FaceCandidate(
                    box=tuple(float(v) for v in f.box),
                    det_score=float(f.score),
                    sharpness=float(f.sharpness),
                    embedding=f.embedding,
                )
            )
        return out


def best_face_embedding(
    candidates: List[FaceCandidate], quality: FaceQuality
) -> Optional[Tuple[np.ndarray, FaceCandidate]]:
    """The largest quality-passing face's embedding, or None.

    A candidate is usable only when it carries an embedding AND clears
    the quality gate on its own measurements — the gate is applied here,
    at the point of use, so an adapter that embeds indiscriminately
    cannot sneak a blurry or tiny face into a match.
    """
    usable = []
    for cand in candidates:
        if cand.embedding is None:
            continue
        ok, _reason = face_quality_ok(quality, cand.width_px, cand.det_score, cand.sharpness)
        if ok:
            usable.append(cand)
    if not usable:
        return None
    best = max(usable, key=lambda c: c.width_px * (c.box[3] - c.box[1]))
    return best.embedding, best


def create_face_embedder(
    model_dir: str = "", quality: Optional[FaceQuality] = None
) -> FaceEmbedder:
    """The ONNX slot when its model directory is configured and loads.

    Falls back to :class:`NullFaceEmbedder` — with the reason in the
    log — when no directory is configured, or the YuNet/AuraFace files
    are absent or fail their sha256 pins. Mirrors
    ``worker.appearance.create_embedder``'s fail-off discipline.
    """
    directory = model_dir or os.getenv("PERSONS_FACE_MODEL_DIR", "") or os.getenv("FACE_MODEL_DIR", "")
    if not directory:
        log.info("person identification: no face model directory configured; face matching off")
        return NullFaceEmbedder()
    adapter = OnnxFaceEmbedder(directory, quality)
    if not adapter.available:
        log.warning(
            "person identification: face models in %s not usable (%s); face matching off",
            directory, adapter.error or "engine unavailable",
        )
        return NullFaceEmbedder()
    return adapter
