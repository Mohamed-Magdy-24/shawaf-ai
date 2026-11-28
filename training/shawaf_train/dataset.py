"""Training data loader: letterbox to a square, flip and colour jitter, YOLOX target layout."""
import os
from typing import Tuple

import cv2
import numpy as np
import torch
from torch.utils.data import Dataset

from shawaf_train.imaging import IMAGE_EXT, augment, letterbox, read_labels


class DetectionSet(Dataset):
    def __init__(self, root: str, split: str, imgsz: int, max_boxes: int, augment: bool):
        self.dir = os.path.join(root, split)
        self.files = sorted(f for f in os.listdir(os.path.join(self.dir, "images")) if f.lower().endswith(IMAGE_EXT))
        self.imgsz, self.max_boxes, self.augment = imgsz, max_boxes, augment

    def __len__(self) -> int:
        return len(self.files)

    def item(self, i: int) -> Tuple[np.ndarray, np.ndarray]:
        fn = self.files[i]
        img = cv2.imread(os.path.join(self.dir, "images", fn))
        lab = read_labels(os.path.join(self.dir, "labels", os.path.splitext(fn)[0] + ".txt"))
        return img, lab

    def __getitem__(self, i: int):
        img, lab = self.item(i)
        if self.augment:
            img, lab = augment(img, lab)
        canvas, r = letterbox(img, self.imgsz)
        t = np.zeros((self.max_boxes, 5), np.float32)
        lab = lab[: self.max_boxes]
        xyxy = lab[:, 1:5] * r
        t[: len(lab), 0] = lab[:, 0]
        t[: len(lab), 1] = (xyxy[:, 0] + xyxy[:, 2]) / 2
        t[: len(lab), 2] = (xyxy[:, 1] + xyxy[:, 3]) / 2
        t[: len(lab), 3] = xyxy[:, 2] - xyxy[:, 0]
        t[: len(lab), 4] = xyxy[:, 3] - xyxy[:, 1]
        # YOLOX takes BGR in 0..255, channels first
        return torch.from_numpy(canvas.transpose(2, 0, 1).astype(np.float32)), torch.from_numpy(t)
