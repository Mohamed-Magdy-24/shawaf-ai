import os

import cv2
import numpy as np
import pytest

from shawaf_train.config import load_config, validate
from shawaf_train.prepare import prepare, split_for
from shawaf_train.imaging import letterbox, augment

FRACTIONS = {"train": 0.8, "val": 0.1, "test": 0.1}


def test_split_is_stable_and_roughly_proportional():
    names = [f"img{i}" for i in range(2000)]
    first = [split_for(n, FRACTIONS, 7) for n in names]
    assert first == [split_for(n, FRACTIONS, 7) for n in names]
    assert 0.74 < first.count("train") / len(first) < 0.86


def test_unknown_class_in_map_is_rejected():
    with pytest.raises(ValueError):
        validate({"classes": ["a"], "sources": {"s": {"class_map": {"x": "b"}}}})


def test_env_variable_is_required(tmp_path, monkeypatch):
    p = tmp_path / "c.yaml"
    p.write_text("classes: [a]\nsources: {}\nx: ${NOT_SET_ANYWHERE}\n")
    monkeypatch.delenv("NOT_SET_ANYWHERE", raising=False)
    with pytest.raises(KeyError):
        load_config(str(p))


def test_letterbox_keeps_aspect():
    img = np.zeros((100, 200, 3), np.uint8)
    out, r = letterbox(img, 64)
    assert out.shape == (64, 64, 3) and r == 0.32


def test_flip_mirrors_boxes():
    img = np.zeros((10, 100, 3), np.uint8)
    lab = np.array([[0, 10, 0, 30, 10]], np.float32)
    import random
    class R(random.Random):
        def random(self): return 0.0
    _, out = augment(img, lab, R())
    assert list(out[0]) == [0, 70, 0, 90, 10]


def make_yolo(root, names, n):
    for split in ("train", "test"):
        os.makedirs(f"{root}/{split}/images"); os.makedirs(f"{root}/{split}/labels")
        for i in range(n):
            img = np.full((60, 80, 3), 10 * i + (5 if split == "test" else 0), np.uint8)
            cv2.imwrite(f"{root}/{split}/images/{i}.jpg", img)
            open(f"{root}/{split}/labels/{i}.txt", "w").write("0 0.5 0.5 0.5 0.5\n")


def test_prepare_maps_classes_keeps_split_and_reports_missing(tmp_path):
    src = tmp_path / "src"
    make_yolo(str(src), ["thing"], 3)
    cfg = {
        "classes": ["a", "b"],
        "sources": {"one": {"format": "yolo", "path": str(src), "names": ["thing"], "class_map": {"thing": "b"}, "splits": {"train": "train", "test": "test"}},
                    "gone": {"format": "yolo", "path": str(tmp_path / "nope"), "class_map": {}}},
        "data": {"work_dir": str(tmp_path / "out"), "seed": 1, "split_fractions": FRACTIONS, "min_box_px": 4, "max_images_per_source": 0},
    }
    m = prepare(cfg)
    assert m["sources"]["gone"]["status"] == "missing"
    assert m["images"]["train"] == 3 and m["images"]["test"] == 3
    assert m["boxes"]["train"] == {"a": 0, "b": 3}
    line = open(next(os.path.join(tmp_path, "out", "train", "labels", f) for f in os.listdir(tmp_path / "out" / "train" / "labels"))).read().split()
    assert line[0] == "1"
    m2 = prepare(cfg)           # a rerun gives the same dataset, with nothing left over
    assert m2["images"] == m["images"]
