"""Exports a checkpoint to ONNX plus a model.json the worker reads (classes, input size, preprocessing).

    python -m shawaf_train.export --config configs/factory_v1.yaml [--checkpoint path]

The ONNX output is already decoded: [1, N, 5 + classes] with centre x, centre y, width, height in input pixels,
then objectness, then one score per class. The worker only filters and runs NMS.
"""
import argparse
import json
import os
from typing import Dict

import torch

from shawaf_train.config import load_config
from shawaf_train.model import build, sha256_file

MODEL_FILE, META_FILE = "model.onnx", "model.json"


def export(cfg: Dict, checkpoint: str = "") -> str:
    classes, t, e = cfg["classes"], cfg["train"], cfg["export"]
    ck = torch.load(checkpoint or os.path.join(t["checkpoint_dir"], "last.pt"), map_location="cpu", weights_only=False)
    model = build(cfg, len(classes))
    model.load_state_dict(ck["model"])
    model.eval()
    model.head.decode_in_inference = True
    os.makedirs(e["out_dir"], exist_ok=True)
    path = os.path.join(e["out_dir"], MODEL_FILE)
    dummy = torch.zeros(1, 3, t["imgsz"], t["imgsz"])
    torch.onnx.export(model, dummy, path, input_names=["images"], output_names=["output"], opset_version=e["opset"], dynamo=False)
    meta = {
        "name": cfg["name"], "classes": classes, "imgsz": t["imgsz"], "epochs_trained": ck["epoch"],
        "input": {"layout": "NCHW", "colour": "BGR", "range": "0-255", "letterbox_pad": 114},
        "output": "decoded: cx, cy, w, h, objectness, class scores",
        "onnx_sha256": sha256_file(path), "licence_of_code": "YOLOX Apache-2.0",
    }
    with open(os.path.join(e["out_dir"], META_FILE), "w", encoding="utf-8") as f:
        json.dump(meta, f, indent=2)
    return path


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    ap.add_argument("--checkpoint", default="")
    a = ap.parse_args()
    print(export(load_config(a.config), a.checkpoint))


if __name__ == "__main__":
    main()
