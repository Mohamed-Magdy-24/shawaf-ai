"""The gold gate: evaluate a candidate model on the frozen gold set and
let the server decide whether it may ever be promoted.

Design doc s.6 sets the promotion rule: a candidate ships only when it
beats the deployed model on the frozen gold set on BOTH precision and
recall for every safety class. This module is the pipeline step that
produces the evidence for that decision:

1. It scores a candidate against the gold reference labels — the same
   IoU >= 0.5 greedy matching the training track's ``eval_gold.py``
   uses, so the numbers here and the numbers there are the same
   numbers. The gold set is evaluation-only: nothing in this module
   reads it for training, and the reference file it consumes is the
   frozen one the training track produced.
2. It computes the gate verdict locally (``gate_verdict`` mirrors the
   backend's ``ports.GateCheck`` rule for rule) so an operator can see
   the outcome before anything is sent — a dry run is fully supported.
3. It submits the candidate's per-class metrics to edged
   (``POST /api/v1/edge/learning/gate-evaluations``). The SERVER
   recomputes the verdict against the production model's recorded
   metrics and stores it immutably; this step's local verdict is a
   preview, never the record. Promotion is a separate admin action on
   the backend — this module has no code path that deploys anything.

Predictions come from a file in the eval_gold format
(``{image: [[class_id, x0, y0, x1, y1, confidence], ...]}``, normalised
coordinates) or, when ultralytics is installed on the training host,
from running a YOLO weights file over the gold images directly.

CLI:
    python -m worker.learning.gold_gate \
        --gold-ref ref.json --candidate-preds preds.json \
        --candidate-version v12 --dry-run
    python -m worker.learning.gold_gate \
        --gold-ref ref.json --candidate-model runs/v12/best.pt \
        --gold-images dataset/gold/images --candidate-version v12 \
        --api-base http://127.0.0.1:8080 --token "$WORKER_TOKEN"

Exit codes: 0 when the gate passes, 2 when it refuses, 1 on any error.
"""

import argparse
import json
import logging
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Dict, List, Optional, Sequence

log = logging.getLogger(__name__)

#: The class vocabulary, in id order — annotation/classes.yaml and the
#: training track's labelmap agree on it.
CLASS_NAMES = [
    "carton_intact", "carton_damaged", "bag", "raw_cake", "raw_cake_defect",
    "person", "person_no_mask", "person_no_hairnet", "person_smoking",
    "forklift", "car", "truck_trailer", "pallet",
]

#: The canonical safety classes — the same set the backend's gate
#: enforces (ports.SafetyClasses). Safety is never taken from a metrics
#: file's say-so on either side.
SAFETY_CLASSES = ("person_no_hairnet", "person_no_mask", "person_smoking")

#: The gate-evaluation path, registered in the backend behind
#: ``workerAuthMiddleware``.
GATE_PATH = "/api/v1/edge/learning/gate-evaluations"

IOU_THRESHOLD = 0.5


def iou(a: Sequence[float], b: Sequence[float]) -> float:
    """Intersection over union of two [cls, x0, y0, x1, y1, ...] boxes.

    Identical to the training track's eval_gold matching geometry.
    """
    x0, y0 = max(a[1], b[1]), max(a[2], b[2])
    x1, y1 = min(a[3], b[3]), min(a[4], b[4])
    inter = max(0.0, x1 - x0) * max(0.0, y1 - y0)
    union = (a[3] - a[1]) * (a[4] - a[2]) + (b[3] - b[1]) * (b[4] - b[2]) - inter
    return inter / union if union > 0 else 0.0


def evaluate(reference: Dict[str, list], predictions: Dict[str, list],
             iou_threshold: float = IOU_THRESHOLD) -> List[dict]:
    """Per-class precision/recall of predictions against the gold reference.

    Both arguments map image names to box lists in the eval_gold format.
    Matching is greedy by descending confidence at IoU >= threshold,
    exactly like eval_gold.py, so a candidate scored here is scored the
    same way the training track scores it. Every class is reported with
    its counts; precision/recall are None when their denominator is zero
    (the class was never predicted, or the gold set holds no instance) —
    an absent number, never a fabricated zero.
    """
    per: Dict[int, List[int]] = {}
    for name in sorted(set(reference) | set(predictions)):
        refs = sorted(reference.get(name, []), key=lambda b: -b[5])
        preds = sorted(predictions.get(name, []), key=lambda b: -b[5])
        used = set()
        for p in preds:
            counts = per.setdefault(int(p[0]), [0, 0, 0])
            hit = None
            for j, r in enumerate(refs):
                if j in used or int(r[0]) != int(p[0]):
                    continue
                if iou(p, r) >= iou_threshold:
                    hit = j
                    break
            if hit is not None:
                used.add(hit)
                counts[0] += 1  # TP
            else:
                counts[1] += 1  # FP
        for j, r in enumerate(refs):
            if j not in used:
                per.setdefault(int(r[0]), [0, 0, 0])[2] += 1  # FN
    out = []
    for class_id, name in enumerate(CLASS_NAMES):
        tp, fp, fn = per.get(class_id, [0, 0, 0])
        out.append({
            "class": name,
            "safety": name in SAFETY_CLASSES,
            "tp": tp, "fp": fp, "fn": fn,
            "precision": (tp / (tp + fp)) if tp + fp else None,
            "recall": (tp / (tp + fn)) if tp + fn else None,
        })
    return out


def gate_classes(metrics: List[dict]) -> List[dict]:
    """Shape evaluation output into gate-evaluation payload classes.

    Every canonical safety class is always present — with None metrics
    when the gold set gave it no support — because the gate fails an
    unevaluated safety class rather than judging without it. Non-safety
    classes ride along only when they were seen at all.
    """
    out = []
    for m in metrics:
        if not m["safety"] and m["tp"] + m["fp"] + m["fn"] == 0:
            continue
        out.append({
            "class": m["class"], "safety": m["safety"],
            "precision": m["precision"], "recall": m["recall"],
        })
    return out


def gate_verdict(candidate: List[dict], production: Optional[List[dict]]) -> dict:
    """The promotion rule, mirrored from the backend's ports.GateCheck.

    candidate / production are payload-shaped class lists
    ({"class", "safety", "precision", "recall"}); production is None
    when no production model is recorded (bootstrap). The server's
    verdict is the one that counts — this exists so a dry run shows the
    same answer the server will give.
    """
    prod = {m["class"]: m for m in (production or [])}
    cand = {m["class"]: m for m in candidate}
    classes = []
    for m in candidate:
        if m["class"] not in SAFETY_CLASSES:
            entry = dict(m)
            p = prod.get(m["class"])
            if (p is not None and m["precision"] is not None and m["recall"] is not None
                    and p["precision"] is not None and p["recall"] is not None):
                entry["passed"] = m["precision"] >= p["precision"] and m["recall"] >= p["recall"]
            classes.append(entry)
    improved = False
    failure = ""
    for name in SAFETY_CLASSES:
        c = cand.get(name)
        if c is None:
            classes.append({"class": name, "safety": True, "precision": None, "recall": None, "passed": False})
            failure = failure or f"safety class {name} was not evaluated"
            continue
        entry = dict(c)
        entry["safety"] = True
        if c["precision"] is None or c["recall"] is None:
            entry["passed"] = False
            failure = failure or f"safety class {name} has no complete gold metrics"
        elif production is None:
            entry["passed"] = True
        else:
            p = prod.get(name)
            if p is None or p["precision"] is None or p["recall"] is None:
                entry["passed"] = False
                failure = failure or f"no production baseline recorded for safety class {name}"
            else:
                entry["passed"] = c["precision"] >= p["precision"] and c["recall"] >= p["recall"]
                if c["precision"] > p["precision"] or c["recall"] > p["recall"]:
                    improved = True
                if not entry["passed"] and not failure:
                    failure = f"candidate does not beat production on safety class {name}"
        classes.append(entry)
    if failure:
        return {"passed": False, "detail": failure, "classes": classes}
    if production is None:
        return {"passed": True, "detail": "bootstrap evaluation: no production model recorded", "classes": classes}
    if not improved:
        return {"passed": False, "detail": "candidate matches production on every safety class; a tie is not a win", "classes": classes}
    return {"passed": True, "detail": "candidate beats production on every safety class", "classes": classes}


def run_yolo_predictions(model_path: str, images_dir: str,
                         conf: float = 0.25, imgsz: int = 640) -> Dict[str, list]:
    """Run a YOLO weights file over the gold images (training host only).

    ultralytics is imported lazily: the gate's scoring and verdict code
    has no model dependency, and most environments that run it never
    take this path — they score prediction files the training run
    already produced. Output is in the eval_gold format.
    """
    try:
        from ultralytics import YOLO
    except ImportError as exc:
        raise RuntimeError(
            "ultralytics is not installed on this host; produce a predictions "
            "file with the training run and pass --candidate-preds instead"
        ) from exc
    names = sorted(os.listdir(images_dir))
    model = YOLO(model_path)
    results = model.predict(
        source=[os.path.join(images_dir, n) for n in names],
        imgsz=imgsz, conf=conf, device="cpu", verbose=False,
    )
    preds: Dict[str, list] = {}
    for name, r in zip(names, results):
        height, width = r.orig_shape[0], r.orig_shape[1]
        boxes = []
        for b in r.boxes:
            x0, y0, x1, y1 = (float(v) for v in b.xyxy[0])
            boxes.append([int(b.cls[0]), x0 / width, y0 / height,
                          x1 / width, y1 / height, round(float(b.conf[0]), 3)])
        preds[name] = boxes
    return preds


def _post_json(url: str, token: str, payload: dict, timeout: float = 10) -> dict:
    """POST and parse the JSON answer — worker.edge_http's http_post
    discards the body, and the gate's whole point is the server's
    verdict, so this step needs the answer. Scheme discipline matches
    edge_http: only http/https ever carries the token."""
    from worker.edge_http import EdgeHTTPError

    if urllib.parse.urlparse(url).scheme not in ("http", "https"):
        raise ValueError("edged URL must start with http:// or https://")
    req = urllib.request.Request(
        url, data=json.dumps(payload).encode(), method="POST",
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:  # nosec B310 - scheme checked above
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        raise EdgeHTTPError(e.code, url) from e


def submit_gate_evaluation(base_url: str, token: str, candidate_version: str,
                           classes: List[dict], artifact_ref: str = "") -> dict:
    """Submit candidate metrics to edged and return the SERVER's verdict."""
    payload = {"candidate_version": candidate_version, "classes": classes}
    if artifact_ref:
        payload["artifact_ref"] = artifact_ref
    return _post_json(base_url.rstrip("/") + GATE_PATH, token, payload)


def _load_json(path: str) -> dict:
    with open(path, "r", encoding="utf-8") as fh:
        return json.load(fh)


def _load_boxes(path: str) -> Dict[str, list]:
    """Load a box file in either shape the training track produces:
    the eval_gold dict (``{image: [boxes]}``) or the resumable
    gold_ref JSONL (one ``{"file": image, "boxes": [...]}`` per line).
    """
    with open(path, "r", encoding="utf-8") as fh:
        text = fh.read()
    if path.endswith(".jsonl") or text.lstrip().startswith('{"file"'):
        out: Dict[str, list] = {}
        for line in text.splitlines():
            line = line.strip()
            if line:
                row = json.loads(line)
                out[row["file"]] = row.get("boxes", [])
        return out
    return json.loads(text)


def _production_metrics(path: Optional[str]) -> Optional[List[dict]]:
    """Load recorded production metrics for a local (dry-run) verdict.

    Accepts either a bare list of payload-shaped classes or the
    model-status shape ({"gold_gate": {"classes": [...]}}).
    """
    if not path:
        return None
    data = _load_json(path)
    if isinstance(data, dict):
        data = data.get("gold_gate", {}).get("classes", [])
    return [{"class": m["class"], "safety": bool(m.get("safety")),
             "precision": m.get("precision"), "recall": m.get("recall")} for m in data]


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="gold_gate",
        description="Evaluate a candidate model on the frozen gold set and submit the metrics to the governed gate.",
    )
    parser.add_argument("--gold-ref", required=True, help="gold reference labels JSON (eval_gold format)")
    parser.add_argument("--candidate-preds", help="candidate predictions JSON (eval_gold format)")
    parser.add_argument("--candidate-model", help="YOLO weights to run over --gold-images instead")
    parser.add_argument("--gold-images", help="gold image directory (with --candidate-model)")
    parser.add_argument("--candidate-version", required=True)
    parser.add_argument("--artifact-ref", default="")
    parser.add_argument("--production-metrics", help="recorded production metrics JSON, for the local verdict")
    parser.add_argument("--api-base", default=os.getenv("EDGED_HTTP_ADDR", ""))
    parser.add_argument("--token", default=os.getenv("EDGE_SERVICE_TOKEN") or os.getenv("WORKER_TOKEN", ""))
    parser.add_argument("--dry-run", action="store_true", help="compute and print the local verdict; submit nothing")
    args = parser.parse_args(argv)

    try:
        reference = _load_boxes(args.gold_ref)
        if args.candidate_preds:
            predictions = _load_boxes(args.candidate_preds)
        elif args.candidate_model and args.gold_images:
            predictions = run_yolo_predictions(args.candidate_model, args.gold_images)
        else:
            parser.error("one of --candidate-preds or --candidate-model + --gold-images is required")
        metrics = evaluate(reference, predictions)
        classes = gate_classes(metrics)
        production = _production_metrics(args.production_metrics)
        local = gate_verdict(classes, production)
        report = {
            "candidate_version": args.candidate_version,
            "metrics": metrics,
            "local_verdict": local,
        }
        if not args.dry_run:
            if not args.api_base or not args.token:
                print("error: --api-base and a worker token are required unless --dry-run", file=sys.stderr)
                return 1
            report["server_verdict"] = submit_gate_evaluation(
                args.api_base, args.token, args.candidate_version, classes, args.artifact_ref)
        print(json.dumps(report, indent=1))
        verdict = report.get("server_verdict", local)
        return 0 if verdict.get("passed") else 2
    except Exception as exc:  # the step reports, never tracebacks, its failures
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
