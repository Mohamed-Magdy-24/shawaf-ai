"""Regression checks for the bundled, checksum-verified COCO detector."""
import os
from pathlib import Path
from unittest.mock import patch
import numpy as np
from worker.config import WorkerConfig
from worker.inference import ONNXDetector

MODEL = Path(__file__).resolve().parents[2] / 'data/models/yolox_nano_fp32.onnx'

def test_onnx_environment_path_and_explicit_override():
    with patch.dict(os.environ, {'ONNX_MODEL_PATH': '/app/models/yolox_nano_fp32.onnx'}, clear=True):
        assert WorkerConfig().model_path == '/app/models/yolox_nano_fp32.onnx'
        assert WorkerConfig(model_path='/cli/model.onnx').model_path == '/cli/model.onnx'

def test_verified_coco_model_contract():
    detector = ONNXDetector(str(MODEL))
    assert detector.is_coco_yolox
    assert not detector.supports_ppe
    assert len(detector.labels) == 80
    assert detector.labels[0] == 'person'
    assert detector.labels[5] == 'bus'
    assert not set(detector.labels) & {'hard_hat', 'safety_vest', 'no_hard_hat', 'no_safety_vest'}
    image = np.full((416, 416, 3), (10, 20, 230), dtype=np.uint8)
    tensor, _, _ = detector.preprocess(image)
    assert tensor[0, :, 0, 0].tolist() == [10, 20, 230]
