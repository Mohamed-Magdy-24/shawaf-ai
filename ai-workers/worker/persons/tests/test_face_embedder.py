"""Face embedder port: null adapter, ONNX slot honesty, quality gate.

No face model files exist in this repository, so the ONNX slot's
unavailable path is what these tests pin — plus the gate and the
best-face selection, exercised with synthetic candidates.
"""
import numpy as np
import pytest

from worker.persons.face_embedder import (
    FaceCandidate,
    NullFaceEmbedder,
    OnnxFaceEmbedder,
    best_face_embedding,
    create_face_embedder,
)
from worker.persons.quality import FaceQuality, face_quality_ok

QUALITY = FaceQuality(min_face_px=48, min_det_score=0.8, min_sharpness=40.0)


def _image():
    return np.zeros((120, 160, 3), dtype=np.uint8)


def _candidate(width=80.0, height=80.0, score=0.95, sharpness=120.0, embedding=None):
    return FaceCandidate(
        box=(10.0, 10.0, 10.0 + width, 10.0 + height),
        det_score=score,
        sharpness=sharpness,
        embedding=embedding,
    )


def test_null_embedder_is_unavailable_and_finds_nothing():
    embedder = NullFaceEmbedder()
    assert embedder.available is False
    assert embedder.faces(_image()) == []


def test_factory_without_a_model_dir_returns_the_null_adapter(monkeypatch):
    monkeypatch.delenv("PERSONS_FACE_MODEL_DIR", raising=False)
    monkeypatch.delenv("FACE_MODEL_DIR", raising=False)
    embedder = create_face_embedder("")
    assert isinstance(embedder, NullFaceEmbedder)
    assert embedder.available is False


def test_factory_with_a_missing_model_dir_falls_back_to_null(tmp_path):
    embedder = create_face_embedder(str(tmp_path / "no-models-here"))
    assert isinstance(embedder, NullFaceEmbedder)
    assert embedder.available is False


def test_onnx_slot_without_model_files_reports_unavailable(tmp_path):
    # An empty directory: neither yunet.onnx nor auraface.onnx exists.
    adapter = OnnxFaceEmbedder(str(tmp_path))
    assert adapter.available is False
    assert adapter.error  # the engine says why
    assert adapter.faces(_image()) == []


def test_onnx_slot_with_unpinned_files_still_unavailable(tmp_path):
    # Files present but no FACE_MODEL_SHA256 pins: the engine refuses
    # them (a swapped weight file must not silently load).
    (tmp_path / "yunet.onnx").write_bytes(b"not a model")
    (tmp_path / "auraface.onnx").write_bytes(b"not a model")
    adapter = OnnxFaceEmbedder(str(tmp_path))
    assert adapter.available is False
    assert adapter.faces(_image()) == []


def test_quality_gate_accepts_a_good_face():
    ok, reason = face_quality_ok(QUALITY, width_px=80.0, det_score=0.95, sharpness=120.0)
    assert ok and reason == ""


@pytest.mark.parametrize(
    "width,score,sharp,reason",
    [
        (30.0, 0.95, 120.0, "face too small"),
        (80.0, 0.50, 120.0, "low detector confidence"),
        (80.0, 0.95, 10.0, "too blurry"),
    ],
)
def test_quality_gate_refuses_with_reasons(width, score, sharp, reason):
    ok, why = face_quality_ok(QUALITY, width_px=width, det_score=score, sharpness=sharp)
    assert not ok and why == reason


def test_best_face_picks_the_largest_quality_passing_face():
    small = _candidate(width=50.0, height=50.0, embedding=np.array([1.0, 0.0], np.float32))
    large = _candidate(width=90.0, height=90.0, embedding=np.array([0.0, 1.0], np.float32))
    chosen = best_face_embedding([small, large], QUALITY)
    assert chosen is not None
    embedding, face = chosen
    assert face is large
    assert np.allclose(embedding, [0.0, 1.0])


def test_best_face_skips_faces_without_embeddings_and_failing_faces():
    no_embedding = _candidate(width=90.0, height=90.0, embedding=None)
    blurry = _candidate(width=90.0, height=90.0, sharpness=5.0,
                        embedding=np.array([1.0, 0.0], np.float32))
    tiny = _candidate(width=20.0, height=20.0, embedding=np.array([1.0, 0.0], np.float32))
    assert best_face_embedding([no_embedding, blurry, tiny], QUALITY) is None
    assert best_face_embedding([], QUALITY) is None
