"""Fine-tunes YOLOX-nano on the merged dataset.

    python -m shawaf_train.train --config configs/factory_v1.yaml [--resume]

Checkpoint after every epoch (so a stop loses at most one epoch), one JSON line per epoch in train_log.jsonl.
"""
import argparse
import json
import math
import os
import time
from typing import Dict

import torch
from torch.utils.data import DataLoader

from shawaf_train.config import load_config
from shawaf_train.dataset import DetectionSet
from shawaf_train.model import build, load_coco_init


def lr_at(step: int, total: int, warmup: int, base: float) -> float:
    if step < warmup:
        return base * (step + 1) / max(warmup, 1)
    return base * 0.5 * (1 + math.cos(math.pi * (step - warmup) / max(total - warmup, 1))) * 0.99 + base * 0.01


def train(cfg: Dict, resume: bool = False, warm_start: str = "") -> str:
    """Trains and returns the path of the last checkpoint.
    warm_start: a checkpoint of an earlier model to continue from (shorter schedule, lower rate: a retrain);
    without it the model starts from the COCO weights."""
    t = cfg["train"]
    epochs = int(t["retrain_epochs"] if warm_start else t["epochs"])
    base_lr = float(t["retrain_base_lr"] if warm_start else t["base_lr"])
    if t["threads"]:
        torch.set_num_threads(int(t["threads"]))
    classes = cfg["classes"]
    ds = DetectionSet(cfg["data"]["work_dir"], "train", t["imgsz"], t["max_boxes"], augment=True)
    if len(ds) == 0:
        raise SystemExit("no training images: run shawaf_train.prepare first")
    loader = DataLoader(ds, batch_size=t["batch_size"], shuffle=True, num_workers=0, drop_last=len(ds) >= t["batch_size"])
    model = build(cfg, len(classes))
    if warm_start:
        model.load_state_dict(torch.load(warm_start, map_location="cpu", weights_only=False)["model"])
    else:
        load_coco_init(model, cfg)
    ckpt_dir = t["checkpoint_dir"]
    os.makedirs(ckpt_dir, exist_ok=True)
    last = os.path.join(ckpt_dir, "last.pt")
    start, done_steps = 0, 0
    every = int(t.get("checkpoint_every_steps", 0))
    params = [p for p in model.parameters() if p.requires_grad]
    opt = torch.optim.SGD(params, lr=t["base_lr"], momentum=0.9, weight_decay=t["weight_decay"], nesterov=True)
    if resume and os.path.isfile(last):
        ck = torch.load(last, map_location="cpu", weights_only=False)
        model.load_state_dict(ck["model"])
        opt.load_state_dict(ck["opt"])
        start, done_steps = ck["epoch"], int(ck.get("step_in_epoch", 0))
    steps_per_epoch = len(loader)
    total, warm = epochs * steps_per_epoch, t["warmup_epochs"] * steps_per_epoch
    log = open(os.path.join(ckpt_dir, "train_log.jsonl"), "a", encoding="utf-8")
    for epoch in range(start, epochs):
        model.train()
        freeze = epoch < t["freeze_backbone_epochs"]
        for p in model.backbone.parameters():
            p.requires_grad = not freeze
        t0, loss_sum = time.time(), 0.0
        skip, done_steps = done_steps, 0   # a part-finished epoch continues with the steps it still owes
        for i, (x, y) in enumerate(loader, start=skip):
            if i >= steps_per_epoch:
                break
            for g in opt.param_groups:
                g["lr"] = lr_at(epoch * steps_per_epoch + i, total, warm, base_lr * t["batch_size"] / 64)
            out = model(x, y)
            opt.zero_grad()
            out["total_loss"].backward()
            torch.nn.utils.clip_grad_norm_(params, 10.0)
            opt.step()
            loss_sum += float(out["total_loss"].detach())
            if every and (i + 1) % every == 0 and i + 1 < steps_per_epoch:
                torch.save({"model": model.state_dict(), "opt": opt.state_dict(), "epoch": epoch, "step_in_epoch": i + 1, "classes": classes}, last)
        row = {"epoch": epoch + 1, "loss": loss_sum / max(steps_per_epoch, 1), "sec": round(time.time() - t0, 1), "images": len(ds)}
        log.write(json.dumps(row) + "\n")
        log.flush()
        print(row, flush=True)
        torch.save({"model": model.state_dict(), "opt": opt.state_dict(), "epoch": epoch + 1, "classes": classes}, last)
    return last


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    ap.add_argument("--resume", action="store_true")
    a = ap.parse_args()
    print(train(load_config(a.config), a.resume))


if __name__ == "__main__":
    main()
