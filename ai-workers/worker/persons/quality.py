"""The face quality gate for governed person identification.

A face embedding is only as trustworthy as the face it came from. Before
any embedding is matched against the enrolled registry — and before an
enrollment-grade embedding would be accepted from a snapshot — the face
must clear three heuristics, the same three the legacy face engine has
always applied (``worker.identity.face_quality_ok``):

- **size**: the face box must be at least ``min_face_px`` wide. Below
  that, the recogniser is interpolating a handful of pixels and two
  different people collapse onto nearby embeddings.
- **detector score**: the face detector's own confidence must clear
  ``min_det_score``; a marginal detection is often not a face at all.
- **sharpness**: the Laplacian-variance of the face crop must clear
  ``min_sharpness``. Motion blur and defocus destroy exactly the
  high-frequency detail face embeddings encode.

Every threshold is a value on :class:`FaceQuality`, built from
``WorkerConfig`` (``PERSONS_MIN_FACE_PX`` / ``PERSONS_MIN_DET_SCORE`` /
``PERSONS_MIN_SHARPNESS``); nothing is hardcoded at a call site. The
gate returns a reason string on refusal so operators can see *why* a
snapshot produced no attribution instead of guessing.
"""

from dataclasses import dataclass
from typing import Tuple


@dataclass(frozen=True)
class FaceQuality:
    """Quality-gate thresholds. Defaults mirror ``IdentityConfig``'s."""

    min_face_px: int = 48
    min_det_score: float = 0.8
    min_sharpness: float = 40.0


def face_quality_ok(
    quality: FaceQuality, width_px: float, det_score: float, sharpness: float
) -> Tuple[bool, str]:
    """True when a detected face is good enough to embed and match."""
    if width_px < quality.min_face_px:
        return False, "face too small"
    if det_score < quality.min_det_score:
        return False, "low detector confidence"
    if sharpness < quality.min_sharpness:
        return False, "too blurry"
    return True, ""


def quality_from_config(config) -> FaceQuality:
    """Build the gate from a WorkerConfig (env-backed PERSONS_* values)."""
    return FaceQuality(
        min_face_px=int(getattr(config, "persons_min_face_px", 48)),
        min_det_score=float(getattr(config, "persons_min_det_score", 0.8)),
        min_sharpness=float(getattr(config, "persons_min_sharpness", 40.0)),
    )
