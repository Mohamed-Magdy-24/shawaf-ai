import os
import pytest

from worker.inference import ONNXDetector, ModelNotAvailableError
from worker.grpc_client import create_intrusion_event_request
from worker.inference import Detection


def test_detector_refuses_missing_model(tmp_path):
    with pytest.raises(ModelNotAvailableError):
        ONNXDetector(str(tmp_path / "nope.onnx"))
    with pytest.raises(ModelNotAvailableError):
        ONNXDetector("")


def _det():
    import inspect
    params = inspect.signature(Detection).parameters
    kwargs = {}
    for name, p in params.items():
        if p.default is not inspect.Parameter.empty:
            continue
        kwargs[name] = {"label": "person", "class_name": "person", "class_id": 0,
                        "confidence": 0.9, "bbox": (0, 0, 10, 10)}.get(name, 0)
    return Detection(**kwargs)


def test_event_request_does_not_invent_model_identity():
    req = create_intrusion_event_request("s", "c", "z", [_det()], "")
    assert req.model_id == ""
    assert req.model_version == ""
    req = create_intrusion_event_request("s", "c", "z", [_det()], "", model_id="m", model_version="sha256:abc")
    assert (req.model_id, req.model_version) == ("m", "sha256:abc")


def test_worker_main_exits_without_model(monkeypatch, tmp_path):
    import worker.main as m
    monkeypatch.setattr("sys.argv", ["worker", "--model-path", str(tmp_path / "missing.onnx")])
    monkeypatch.delenv("MODEL_PATH", raising=False)
    monkeypatch.delenv("ONNX_MODEL_PATH", raising=False)
    monkeypatch.setattr(m, "_pkg_root", str(tmp_path / "pkg"), raising=False)
    with pytest.raises(SystemExit) as e:
        m.main()
    assert e.value.code == 2
