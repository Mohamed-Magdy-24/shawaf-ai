import json

import numpy as np
import onnx
from onnx import TensorProto, helper

from worker.factory_model import FactoryDetector, load_factory_detector

SIZE = 64


def write_model(d, rows, status=None):
    """A model that ignores its input and always answers `rows` (cx, cy, w, h, objectness, one score per class)."""
    arr = np.array([rows], np.float32)
    const = helper.make_tensor("c", TensorProto.FLOAT, arr.shape, arr.flatten().tolist())
    g = helper.make_graph(
        [helper.make_node("Constant", [], ["const"], value=const), helper.make_node("Identity", ["const"], ["output"])],
        "g", [helper.make_tensor_value_info("images", TensorProto.FLOAT, [1, 3, SIZE, SIZE])],
        [helper.make_tensor_value_info("output", TensorProto.FLOAT, list(arr.shape))])
    m = helper.make_model(g, opset_imports=[helper.make_opsetid("", 13)])
    m.ir_version = 8
    onnx.save(m, str(d / "model.onnx"))
    meta = {"classes": ["person", "cigarette"], "imgsz": SIZE, "input": {"letterbox_pad": 114}, "class_status": status or {}}
    (d / "model.json").write_text(json.dumps(meta))


def test_boxes_are_mapped_back_to_the_frame(tmp_path):
    # frame 128 wide x 64 tall: letterbox scale 0.5, so model pixels are half of frame pixels
    write_model(tmp_path, [[16, 16, 8, 8, 0.9, 0.0, 0.95]])
    det = FactoryDetector(str(tmp_path))
    out = det.detect(np.zeros((64, 128, 3), np.uint8))
    assert len(out) == 1 and out[0]["label"] == "cigarette"
    x, y, w, h = out[0]["box"]
    assert (round(x), round(y), round(w), round(h)) == (24, 24, 16, 16)
    assert abs(out[0]["score"] - 0.855) < 1e-3


def test_low_scores_are_dropped_and_classes_do_not_suppress_each_other(tmp_path):
    write_model(tmp_path, [[16, 16, 8, 8, 0.9, 0.9, 0.0], [16, 16, 8, 8, 0.9, 0.0, 0.9], [40, 40, 8, 8, 0.1, 0.5, 0.0]])
    out = FactoryDetector(str(tmp_path)).detect(np.zeros((64, 64, 3), np.uint8))
    assert sorted(o["label"] for o in out) == ["cigarette", "person"]


def test_only_trained_classes_are_usable(tmp_path):
    write_model(tmp_path, [[16, 16, 8, 8, 0.9, 0.9, 0.0]], {"person": "good", "cigarette": "not_trained"})
    det = FactoryDetector(str(tmp_path))
    assert det.usable("person") and not det.usable("cigarette") and not det.usable("fire")


def test_missing_or_broken_files_give_no_detector(tmp_path):
    assert load_factory_detector(str(tmp_path)) is None
    (tmp_path / "factory").mkdir()
    (tmp_path / "factory" / "model.onnx").write_bytes(b"x")
    (tmp_path / "factory" / "model.json").write_text("{}")
    assert load_factory_detector(str(tmp_path)) is None
