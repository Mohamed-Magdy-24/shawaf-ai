"""Turns the operators' verdicts into frames for a person to review. Nothing here trains by itself.

    python -m shawaf_train.feedback --config configs/factory_v1.yaml --base-url https://shawaf.local --site SITE_ID \
        --token-env SHAWAF_TOKEN            # downloads the export from the dashboard backend, then ingests it
    python -m shawaf_train.feedback --config configs/factory_v1.yaml --zip feedback.zip   # ingest a saved export
    python -m shawaf_train.feedback --config configs/factory_v1.yaml --approve fb_ID ...  # after checking the boxes

A verdict says the alarm was right or wrong. It does not say where the boxes are, or that the other boxes in the frame
are right, so no verdict is turned into a label automatically. Every exported frame (wrong, correct or unsure) goes to
<inbox>/to_label with the current model's boxes as a starting point, and verdicts.json beside it records what the
operator said. A person fixes the boxes in CVAT or Label Studio (see footage.py), then --approve moves the checked
frames into <inbox>/reviewed. Only <inbox>/reviewed is read as training data. A reviewed frame with no boxes is a
confirmed negative.
"""
import argparse
import io
import json
import os
import re
import urllib.request
import zipfile
from typing import Callable, Dict, List, Optional

from shawaf_train.config import load_config

STEM_OK = re.compile(r"^[A-Za-z0-9_-]{1,80}$")      # a frame id becomes a file name, so it may not carry a path
VERDICTS = ("correct", "wrong", "unsure")
MAX_IMAGE_BYTES = 10 * 1024 * 1024


Detect = Callable[[bytes], List[dict]]   # JPEG bytes -> [{"label", "box": [x, y, w, h], "score"}]


def _yolo_lines(dets: List[dict], classes: List[str], size) -> List[str]:
    w, h = size
    lines = []
    for d in dets:
        x, y, bw, bh = d["box"]
        x1, y1, x2, y2 = (min(max(v, 0.0), 1.0) for v in (x / w, y / h, (x + bw) / w, (y + bh) / h))
        if x2 > x1 and y2 > y1:
            lines.append(f"{classes.index(d['label'])} {(x1 + x2) / 2:.6f} {(y1 + y2) / 2:.6f} {x2 - x1:.6f} {y2 - y1:.6f}")
    return lines


def _prepare_dir(path: str, classes: List[str]) -> None:
    for d in ("images", "labels"):
        os.makedirs(os.path.join(path, d), exist_ok=True)
    with open(os.path.join(path, "classes.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(classes) + "\n")


def ingest(cfg: Dict, archive: bytes, detect: Optional[Detect] = None) -> Dict[str, int]:
    """Unpacks an export zip into <inbox>/to_label and returns how many frames arrived."""
    import cv2
    import numpy as np
    fb, classes = cfg["feedback"], cfg["classes"]
    review = os.path.join(fb["inbox"], "to_label")
    _prepare_dir(review, classes)
    _prepare_dir(os.path.join(fb["inbox"], "reviewed"), classes)
    verdict_file = os.path.join(review, "verdicts.json")
    verdicts: Dict[str, Dict] = {}
    if os.path.isfile(verdict_file):
        with open(verdict_file, encoding="utf-8") as f:
            verdicts = json.load(f)
    counts = {"wrong": 0, "to_label": 0, "skipped_unreadable": 0, "skipped_malformed": 0, "skipped_already_seen": 0}
    max_bytes = int(fb.get("max_image_bytes", MAX_IMAGE_BYTES))
    with zipfile.ZipFile(io.BytesIO(archive)) as z:
        manifest = json.loads(z.read("manifest.json"))
        counts["skipped_no_clean_frame"] = int(manifest.get("skipped_no_clean_frame", 0))
        for item in manifest["items"]:
            stem = f"fb_{item.get('violation_id', '')}"
            names = z.namelist()
            if (not STEM_OK.match(stem) or item.get("verdict") not in VERDICTS or not item.get("type")
                    or item.get("image") not in names or z.getinfo(item["image"]).file_size > max_bytes):
                counts["skipped_malformed"] += 1
                continue
            if any(os.path.exists(os.path.join(fb["inbox"], d, "images", stem + ".jpg")) for d in ("to_label", "reviewed")):
                counts["skipped_already_seen"] += 1       # never overwrite boxes a person has already fixed or approved
                continue
            data = z.read(item["image"])
            img = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR)
            if img is None:
                counts["skipped_unreadable"] += 1
                continue
            dets = detect(data) if detect else []
            dets = [d for d in dets if d["score"] >= fb["label_conf"] and d["label"] in classes]
            with open(os.path.join(review, "images", stem + ".jpg"), "wb") as f:
                f.write(data)
            with open(os.path.join(review, "labels", stem + ".txt"), "w", encoding="utf-8") as f:
                f.write("\n".join(_yolo_lines(dets, classes, (img.shape[1], img.shape[0]))))
            verdicts[stem] = {"verdict": item["verdict"], "type": item["type"]}
            counts["wrong" if item["verdict"] == "wrong" else "to_label"] += 1
    with open(verdict_file, "w", encoding="utf-8") as f:
        json.dump(verdicts, f, indent=2)
    return counts


def approve(cfg: Dict, stems: List[str]) -> Dict[str, List[str]]:
    """Moves frames a person has checked from to_label into reviewed, the only folder training reads."""
    inbox = cfg["feedback"]["inbox"]
    src, dst = os.path.join(inbox, "to_label"), os.path.join(inbox, "reviewed")
    _prepare_dir(dst, cfg["classes"])
    moved: List[str] = []
    missing: List[str] = []
    for stem in stems:
        if not STEM_OK.match(stem):
            missing.append(stem)
            continue
        pair = [(os.path.join(src, "images", stem + ".jpg"), os.path.join(dst, "images", stem + ".jpg")),
                (os.path.join(src, "labels", stem + ".txt"), os.path.join(dst, "labels", stem + ".txt"))]
        if not all(os.path.isfile(a) for a, _ in pair):
            missing.append(stem)
            continue
        for a, b in pair:
            os.replace(a, b)
        moved.append(stem)
    return {"approved": moved, "not_found": missing}


def fetch(base_url: str, site: str, token: str, uncertain_below: float, limit: int, timeout: float = 120.0) -> bytes:
    url = f"{base_url.rstrip('/')}/api/v1/sites/{site}/feedback/export?uncertain_below={uncertain_below}&limit={limit}"
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(req, timeout=timeout) as r:     # noqa: S310 (the operator names the server)
        return r.read()


def model_detector(cfg: Dict) -> Optional[Detect]:
    """The active model as a labeller, or None when no model is installed yet."""
    import sys
    import cv2
    import numpy as np
    sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "ai-workers"))
    from worker.factory_model import FactoryDetector, META_FILE
    active = cfg["registry"]["active_dir"]
    if not os.path.isfile(os.path.join(active, META_FILE)):
        return None
    det = FactoryDetector(active, threads=cfg["evaluate"]["speed_threads"])
    return lambda jpeg: det.detect(cv2.imdecode(np.frombuffer(jpeg, np.uint8), cv2.IMREAD_COLOR), conf=cfg["feedback"]["label_conf"])


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--zip")
    src.add_argument("--base-url")
    src.add_argument("--approve", nargs="+", metavar="STEM", help="move checked frames from to_label into reviewed")
    ap.add_argument("--site")
    ap.add_argument("--token-env", default="SHAWAF_TOKEN", help="environment variable that holds an administrator token")
    a = ap.parse_args()
    cfg = load_config(a.config)
    if a.approve:
        print(json.dumps(approve(cfg, a.approve), indent=2))
        return
    if a.zip:
        with open(a.zip, "rb") as f:
            blob = f.read()
    else:
        if not a.site:
            raise SystemExit("--site is required with --base-url")
        blob = fetch(a.base_url, a.site, os.environ[a.token_env], cfg["feedback"]["uncertain_below"], cfg["feedback"]["export_limit"])
    print(json.dumps(ingest(cfg, blob, model_detector(cfg)), indent=2))


if __name__ == "__main__":
    main()
