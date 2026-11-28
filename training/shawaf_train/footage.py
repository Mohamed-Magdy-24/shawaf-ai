"""Cuts frames out of the factory's own video so they can be labelled and used for fine-tuning.

    python -m shawaf_train.footage --config configs/factory_v1.yaml --video clip.mp4 --out $DATA_ROOT/own_footage/inbox \
        [--every-sec 2] [--prelabel]

Video can be a file exported from the NVR or an RTSP address held in the environment variable named by --video-env
(the address, which may hold a password, is never printed or stored). Near-identical frames are skipped.
--prelabel runs the current model and writes its boxes as YOLO .txt files, so labelling means fixing boxes, not drawing
them. Open the output folder in CVAT (MIT) or Label Studio (Apache-2.0), correct the boxes, export in YOLO format, and put
the result under own_footage/{train,val,test} with the classes.txt the tool wrote here. Frames stay on this machine.
"""
import argparse
import os
from typing import List, Optional

import cv2
import numpy as np

from shawaf_train.config import load_config


def is_new(frame: np.ndarray, previous: Optional[np.ndarray], min_change: float) -> bool:
    small = cv2.resize(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY), (64, 36)).astype(np.float32)
    return previous is None or float(np.abs(small - previous).mean()) >= min_change


def cut(video: str, out_dir: str, every_sec: float, min_change: float, limit: int, detector=None, classes: Optional[List[str]] = None) -> int:
    cap = cv2.VideoCapture(video)
    if not cap.isOpened():
        raise SystemExit("cannot open the video")
    fps = cap.get(cv2.CAP_PROP_FPS) or 25.0
    step = max(1, int(round(fps * every_sec)))
    os.makedirs(out_dir, exist_ok=True)
    stem = os.path.splitext(os.path.basename(video.split("?")[0]))[0] or "stream"
    prev, saved, n = None, 0, 0
    while saved < limit:
        ok, frame = cap.read()
        if not ok:
            break
        n += 1
        if n % step:
            continue
        if not is_new(frame, prev, min_change):
            continue
        prev = cv2.resize(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY), (64, 36)).astype(np.float32)
        name = f"{stem}_{n:07d}"
        cv2.imwrite(os.path.join(out_dir, name + ".jpg"), frame, [cv2.IMWRITE_JPEG_QUALITY, 92])
        if detector is not None:
            h, w = frame.shape[:2]
            with open(os.path.join(out_dir, name + ".txt"), "w", encoding="utf-8") as f:
                for d in detector.detect(frame, conf=0.25):
                    x, y, bw, bh = d["box"]
                    f.write(f"{classes.index(d['label'])} {(x + bw / 2) / w:.6f} {(y + bh / 2) / h:.6f} {bw / w:.6f} {bh / h:.6f}\n")
        saved += 1
    cap.release()
    with open(os.path.join(out_dir, "classes.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(classes or []) + "\n")
    return saved


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--video")
    src.add_argument("--video-env", help="name of an environment variable that holds the RTSP address")
    ap.add_argument("--out", required=True)
    ap.add_argument("--every-sec", type=float, default=2.0)
    ap.add_argument("--min-change", type=float, default=4.0, help="mean grey-level change needed to keep a frame")
    ap.add_argument("--limit", type=int, default=500)
    ap.add_argument("--prelabel", action="store_true")
    a = ap.parse_args()
    cfg = load_config(a.config)
    video = a.video or os.environ[a.video_env]
    det = None
    if a.prelabel:
        import sys
        sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "ai-workers"))
        from worker.factory_model import FactoryDetector
        det = FactoryDetector(cfg["export"]["out_dir"])
    print("saved", cut(video, a.out, a.every_sec, a.min_change, a.limit, det, cfg["classes"]), "frames to", a.out)


if __name__ == "__main__":
    main()
