"""Readers that turn each public dataset into one common record: (image path, source split, boxes).

A box is (class_name, x1, y1, x2, y2) in pixels. Mapping to the project class list happens in prepare.py.
"""
import json
import os
from typing import Dict, Iterator, List, NamedTuple, Optional, Tuple

import cv2
import yaml

IMAGE_EXT = (".jpg", ".jpeg", ".png", ".bmp")


class Record(NamedTuple):
    image: str
    split: Optional[str]            # the dataset's own split, or None
    boxes: List[Tuple[str, float, float, float, float]]


def _names(src: Dict, root: str) -> List[str]:
    if src.get("names"):
        return list(src["names"])
    path = os.path.join(root, src.get("names_from", "dataset.yaml"))
    with open(path, encoding="utf-8") as f:
        if path.endswith(".txt"):            # one class name per line (CVAT and Label Studio YOLO exports)
            return [ln.strip() for ln in f if ln.strip()]
        names = yaml.safe_load(f)["names"]
    return [names[k] for k in sorted(names)] if isinstance(names, dict) else list(names)


def _image_size(path: str) -> Tuple[int, int]:
    img = cv2.imread(path)
    if img is None:
        raise ValueError(f"unreadable image {path}")
    return img.shape[1], img.shape[0]


def read_yolo(src: Dict) -> Iterator[Record]:
    """YOLO layout: <root>/<split>/images/*.jpg and <root>/<split>/labels/*.txt, or image and .txt side by side in <root>/<split>/ (class cx cy w h, normalised)."""
    root = src["path"]
    names = _names(src, root)
    for split_name, folder in src["splits"].items():
        img_dir = os.path.join(root, folder, "images")
        lab_dir = os.path.join(root, folder, "labels")
        if not os.path.isdir(img_dir):          # flat layout: image and label side by side
            img_dir = lab_dir = os.path.join(root, folder)
        if not os.path.isdir(img_dir):
            continue
        for fn in sorted(os.listdir(img_dir)):
            if not fn.lower().endswith(IMAGE_EXT):
                continue
            image = os.path.join(img_dir, fn)
            label = os.path.join(lab_dir, os.path.splitext(fn)[0] + ".txt")
            boxes = []
            if os.path.isfile(label):
                w = h = None
                with open(label, encoding="utf-8") as f:
                    for line in f:
                        p = line.split()
                        if len(p) < 5:
                            continue
                        if w is None:
                            w, h = _image_size(image)
                        cx, cy, bw, bh = (float(v) for v in p[1:5])
                        boxes.append((names[int(float(p[0]))], (cx - bw / 2) * w, (cy - bh / 2) * h, (cx + bw / 2) * w, (cy + bh / 2) * h))
            yield Record(image, split_name, boxes)


def read_voxel51(src: Dict) -> Iterator[Record]:
    """FiftyOne export: samples.json with relative boxes [x, y, w, h] per image."""
    root = src["path"]
    with open(os.path.join(root, "samples.json"), encoding="utf-8") as f:
        samples = json.load(f)["samples"]
    for s in samples:
        image = os.path.join(root, s["filepath"])
        if not os.path.isfile(image):
            continue
        m = s["metadata"]
        w, h = m["width"], m["height"]
        boxes = []
        for d in (s.get("ground_truth") or {}).get("detections", []):
            x, y, bw, bh = d["bounding_box"]
            boxes.append((d["label"], x * w, y * h, (x + bw) * w, (y + bh) * h))
        yield Record(image, None, boxes)


READERS = {"yolo": read_yolo, "voxel51": read_voxel51}


def read_source(src: Dict) -> Iterator[Record]:
    return READERS[src["format"]](src)
