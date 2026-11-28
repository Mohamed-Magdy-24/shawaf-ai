"""YOLOX-nano (Apache-2.0, Megvii) built from the config, initialised from the COCO weights."""
import hashlib
from typing import Dict

import torch
from yolox.models import YOLOX, YOLOPAFPN, YOLOXHead


def build(cfg: Dict, num_classes: int) -> YOLOX:
    m = cfg["model"]
    model = YOLOX(
        YOLOPAFPN(m["depth"], m["width"], in_features=("dark3", "dark4", "dark5"), depthwise=m["depthwise"]),
        YOLOXHead(num_classes, m["width"], in_channels=[256, 512, 1024], depthwise=m["depthwise"]),
    )
    for mod in model.modules():
        if isinstance(mod, torch.nn.BatchNorm2d):
            mod.eps, mod.momentum = 1e-3, 0.03
    return model


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def load_coco_init(model: YOLOX, cfg: Dict) -> None:
    """Copies every COCO weight whose shape fits. The class layers (80 outputs) stay fresh."""
    path, want = cfg["model"]["init_weights"], cfg["model"].get("init_sha256")
    if want and sha256_file(path) != want:
        raise ValueError(f"{path} does not match the SHA-256 in the config")
    state = torch.load(path, map_location="cpu", weights_only=False)["model"]
    own = model.state_dict()
    keep = {k: v for k, v in state.items() if k in own and own[k].shape == v.shape}
    own.update(keep)
    model.load_state_dict(own)
