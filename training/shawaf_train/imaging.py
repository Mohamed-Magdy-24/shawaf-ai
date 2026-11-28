"""Image and label helpers with no torch dependency (also used by the tests)."""
import os
import random
from typing import Tuple

import cv2
import numpy as np

IMAGE_EXT = (".jpg", ".jpeg", ".png", ".bmp")


def letterbox(img: np.ndarray, size: int) -> Tuple[np.ndarray, float]:
    """Fits the image into size x size, padding with grey. Returns the image and the scale used (same rule as the worker)."""
    h, w = img.shape[:2]
    r = min(size / h, size / w)
    resized = cv2.resize(img, (int(w * r), int(h * r)), interpolation=cv2.INTER_LINEAR)
    canvas = np.full((size, size, 3), 114, np.uint8)
    canvas[:resized.shape[0], :resized.shape[1]] = resized
    return canvas, r


def read_labels(path: str) -> np.ndarray:
    rows = []
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as f:
            for line in f:
                p = line.split()
                if len(p) == 5:
                    rows.append([float(v) for v in p])
    return np.array(rows, dtype=np.float32).reshape(-1, 5)   # class x1 y1 x2 y2


def augment(img: np.ndarray, lab: np.ndarray, rng=random) -> Tuple[np.ndarray, np.ndarray]:
    lab = lab.copy()
    if rng.random() < 0.5:
        img = img[:, ::-1].copy()
        w = img.shape[1]
        lab[:, [1, 3]] = w - lab[:, [3, 1]]
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV).astype(np.float32)
    hsv[..., 0] = (hsv[..., 0] + rng.uniform(-8, 8)) % 180
    hsv[..., 1] = np.clip(hsv[..., 1] * rng.uniform(0.6, 1.4), 0, 255)
    hsv[..., 2] = np.clip(hsv[..., 2] * rng.uniform(0.6, 1.4), 0, 255)
    return cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR), lab
