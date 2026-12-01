"""Turns the operators' verdicts into training data.

    python -m shawaf_train.feedback --config configs/factory_v1.yaml --base-url https://shawaf.local --site SITE_ID \
        --token-env SHAWAF_TOKEN            # downloads the export from the dashboard backend, then ingests it
    python -m shawaf_train.feedback --config configs/factory_v1.yaml --zip feedback.zip   # ingest a saved export

What each verdict becomes (nothing here invents a label that nobody confirmed):
  wrong    the frame goes to <inbox>/hard. The current model labels it, the classes the alarm was about are dropped
           from those labels (an operator said they are not there), the rest stay, so a frame with a real person and
           a wrongly called "no helmet" teaches "helmet or not, but still a person". Without a model, or with no
           detection left, the labels are empty: a pure negative.
  correct  the frame goes to <inbox>/to_label with the model's boxes as a starting point. A confirmed alarm tells us
           the model was right, not where the boxes are, so a person fixes the boxes in CVAT or Label Studio
           (see footage.py) and moves the result into own_footage. It is never trained on unchecked.
  unsure   a frame the model was unsure about, with no verdict yet, goes to <inbox>/to_label too.
Alarms whose type matches no entry in feedback.type_classes are counted and skipped.
"""
import argparse
import io
import json
import os
import urllib.request
import zipfile
from typing import Callable, Dict, List, Optional

from shawaf_train.config import load_config

Detect = Callable[[bytes], List[dict]]   # JPEG bytes -> [{"label", "box": [x, y, w, h], "score"}]


def dropped_classes(violation_type: str, rules: List[Dict]) -> Optional[List[str]]:
    """Classes an alarm of this type is about, or None when no rule covers the type."""
    t = violation_type.lower()
    for r in rules:
        if t.startswith(r["match"]):
            return list(r["drop"])
    return None


def _yolo_lines(dets: List[dict], classes: List[str], size) -> List[str]:
    w, h = size
    lines = []
    for d in dets:
        x, y, bw, bh = d["box"]
        lines.append(f"{classes.index(d['label'])} {(x + bw / 2) / w:.6f} {(y + bh / 2) / h:.6f} {bw / w:.6f} {bh / h:.6f}")
    return lines


def ingest(cfg: Dict, archive: bytes, detect: Optional[Detect] = None) -> Dict[str, int]:
    """Unpacks an export zip into the inbox and returns how many frames went where."""
    import cv2
    import numpy as np
    fb, classes = cfg["feedback"], cfg["classes"]
    hard, review = (os.path.join(fb["inbox"], d) for d in ("hard", "to_label"))
    for d in (hard, review):
        os.makedirs(os.path.join(d, "images"), exist_ok=True)
        os.makedirs(os.path.join(d, "labels"), exist_ok=True)
        with open(os.path.join(d, "classes.txt"), "w", encoding="utf-8") as f:
            f.write("\n".join(classes) + "\n")
    counts = {"hard": 0, "to_label": 0, "skipped_unknown_type": 0, "skipped_unreadable": 0}
    with zipfile.ZipFile(io.BytesIO(archive)) as z:
        manifest = json.loads(z.read("manifest.json"))
        counts["skipped_no_clean_frame"] = int(manifest.get("skipped_no_clean_frame", 0))
        for item in manifest["items"]:
            drop = dropped_classes(item["type"], fb["type_classes"])
            if drop is None:
                counts["skipped_unknown_type"] += 1
                continue
            data = z.read(item["image"])
            img = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR)
            if img is None:
                counts["skipped_unreadable"] += 1
                continue
            dets = detect(data) if detect else []
            dets = [d for d in dets if d["score"] >= fb["label_conf"] and d["label"] in classes]
            is_wrong = item["verdict"] == "wrong"
            if is_wrong:
                dets = [d for d in dets if d["label"] not in drop]
            target = hard if is_wrong else review
            stem = f"fb_{item['violation_id']}"
            with open(os.path.join(target, "images", stem + ".jpg"), "wb") as f:
                f.write(data)
            with open(os.path.join(target, "labels", stem + ".txt"), "w", encoding="utf-8") as f:
                f.write("\n".join(_yolo_lines(dets, classes, (img.shape[1], img.shape[0]))))
            counts["hard" if is_wrong else "to_label"] += 1
    return counts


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
    ap.add_argument("--site")
    ap.add_argument("--token-env", default="SHAWAF_TOKEN", help="environment variable that holds an administrator token")
    a = ap.parse_args()
    cfg = load_config(a.config)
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
