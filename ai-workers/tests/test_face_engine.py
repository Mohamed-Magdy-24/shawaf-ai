import hashlib, os
import numpy as np
import pytest
from worker.face_engine import FaceEngine

MODELS = os.getenv("FACE_MODEL_DIR", "")


def test_unavailable_without_models(tmp_path, monkeypatch):
    monkeypatch.delenv("FACE_MODEL_SHA256", raising=False)
    e = FaceEngine(str(tmp_path))
    assert not e.available and "not found" in e.error
    assert e.analyse(np.zeros((50, 50, 3), np.uint8)) == []


def test_wrong_hash_refused(tmp_path, monkeypatch):
    for n in ("yunet", "auraface"):
        (tmp_path / (n + ".onnx")).write_bytes(b"x")
    monkeypatch.setenv("FACE_MODEL_SHA256", "yunet=" + "0" * 64 + ",auraface=" + "0" * 64)
    e = FaceEngine(str(tmp_path))
    assert not e.available and "sha256" in e.error


def test_missing_pin_refused(tmp_path, monkeypatch):
    for n in ("yunet", "auraface"):
        (tmp_path / (n + ".onnx")).write_bytes(b"x")
    monkeypatch.delenv("FACE_MODEL_SHA256", raising=False)
    assert "pin" in FaceEngine(str(tmp_path)).error


@pytest.mark.skipif(not os.path.isfile(os.path.join(MODELS, "auraface.onnx")), reason="real models not present")
def test_real_models_noface_image(monkeypatch):
    monkeypatch.setenv("FACE_MODEL_SHA256", "yunet=8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4,auraface=d2c9d76203c75749d9fee70353eb7698894f751cd9b6f562752596c553222c01")
    e = FaceEngine(MODELS)
    assert e.available, e.error
    assert e.analyse(np.full((240, 320, 3), 128, np.uint8)) == []
