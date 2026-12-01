"""Merges every available source into one YOLO dataset on the project class list.

    python -m shawaf_train.prepare --config configs/factory_v1.yaml

Writes <work_dir>/{train,val,test}/{images,labels}, a manifest.json with counts per source and class, and never
touches the original files (images are symlinked). Exact duplicate images across sources are dropped so a picture
cannot sit in train and test at once.
"""
import argparse
import hashlib
import json
import os
import random
import shutil
from typing import Dict, List, Sequence

from shawaf_train.config import load_config
from shawaf_train.sources import read_source

SPLITS = ("train", "val", "test")


def split_for(key: str, fractions: Dict[str, float], seed: int, allowed: Sequence[str] = SPLITS) -> str:
    """Stable split from the image's own name, so re-running never moves an image between sets.
    `allowed` limits the choice (the fractions of the allowed splits are scaled to add up to one)."""
    names = [n for n in SPLITS if n in allowed]
    total = sum(fractions[n] for n in names)
    r = int(hashlib.sha1(f"{seed}:{key}".encode()).hexdigest()[:8], 16) / 0xFFFFFFFF
    acc = 0.0
    for name in names:
        acc += fractions[name] / total
        if r <= acc:
            return name
    return names[-1]


def file_digest(path: str) -> str:
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def prepare(cfg: Dict) -> Dict:
    classes: List[str] = cfg["classes"]
    index = {c: i for i, c in enumerate(classes)}
    data = cfg["data"]
    out = data["work_dir"]
    for s in SPLITS:
        shutil.rmtree(os.path.join(out, s), ignore_errors=True)   # a rerun must never keep files from an earlier selection
        os.makedirs(os.path.join(out, s, "images"), exist_ok=True)
        os.makedirs(os.path.join(out, s, "labels"), exist_ok=True)
    cap = data.get("max_images_per_source")
    rng = random.Random(data["seed"])
    seen = set()
    manifest = {"sources": {}, "images": {s: 0 for s in SPLITS}, "boxes": {s: {c: 0 for c in classes} for s in SPLITS}}
    for name, src in cfg["sources"].items():
        if not os.path.isdir(src["path"]):
            manifest["sources"][name] = {"status": "missing", "path": src["path"]}
            continue
        if not src.get("class_map"):
            manifest["sources"][name] = {"status": "no class_map", "path": src["path"]}
            continue
        records = list(read_source(src))
        rng.shuffle(records)
        used = dup = thinned = 0
        for rec in records:
            full = bool(cap) and thinned >= cap
            if full and rec.split not in (None, "test"):
                continue                 # the cap thins train and val only: the test split must not change with it
            boxes = [(index[src["class_map"][b[0]]],) + b[1:] for b in rec.boxes if b[0] in src["class_map"]]
            boxes = [b for b in boxes if b[3] - b[1] >= data["min_box_px"] and b[4] - b[2] >= data["min_box_px"]]
            if not boxes and not src.get("keep_empty"):
                continue
            digest = file_digest(rec.image)
            if digest in seen:
                dup += 1
                continue
            allowed = src.get("assign_splits")     # e.g. operator feedback: never into the frozen test split
            if allowed:
                split = split_for(digest, data["split_fractions"], data["seed"], allowed)
            else:
                split = rec.split if rec.split in SPLITS else split_for(digest, data["split_fractions"], data["seed"])
            if full and split != "test":
                continue
            seen.add(digest)
            stem = f"{name}_{digest[:12]}"
            ext = os.path.splitext(rec.image)[1].lower()
            dst = os.path.join(out, split, "images", stem + ext)
            if os.path.lexists(dst):
                os.remove(dst)
            os.symlink(os.path.abspath(rec.image), dst)
            with open(os.path.join(out, split, "labels", stem + ".txt"), "w", encoding="utf-8") as f:
                for c, x1, y1, x2, y2 in boxes:
                    f.write(f"{c} {x1:.1f} {y1:.1f} {x2:.1f} {y2:.1f}\n")   # absolute pixels, converted at load time
                    manifest["boxes"][split][classes[c]] += 1
            manifest["images"][split] += 1
            used += 1
            thinned += split != "test"
        manifest["sources"][name] = {"status": "used", "images": used, "duplicates_dropped": dup, "licence": src.get("licence", "")}
    with open(os.path.join(out, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
    return manifest


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    m = prepare(load_config(ap.parse_args().config))
    print(json.dumps(m, indent=2))


if __name__ == "__main__":
    main()
