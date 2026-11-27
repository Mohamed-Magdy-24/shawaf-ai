#!/usr/bin/env python3
"""Measures the model-backed safety rules on video clips, on your own PC. It runs the same models and the same
confirmation rules the worker uses, then reports precision, recall and false alerts per hour.

Step 1, run the clips (add --labels when you know where the real events are):
    python3 scripts/eval_clips.py run --clips clips/ --rule ppe_zone --out eval_out [--labels labels.json]

  --rule   ppe_zone (helmet or vest clearly off) or near_miss (person very close to a car, truck, bus or motorcycle)
  --fps    frames per second to look at (default 1; the worker looks at 0.5 for PPE and 2 for near miss)
  labels.json  {"clip_a.mp4": {"events": [12.5, 40.0]}, "clip_b.mp4": {"events": []}}
               events are seconds where something should have been flagged. A clip listed with an empty list is a clip
               where nothing should be flagged. Clips not listed are skipped for scoring.
               A signal counts as right when it comes up to --tolerance seconds (default 15) after a labelled event.

Step 2, when you have no labels, review by eye: open eval_out/review.csv, look at the picture named in each row
(eval_out/frames/), and write y (a real problem) or n (a false alert) in the verdict column. Then:
    python3 scripts/eval_clips.py review --out eval_out
That gives precision and false alerts per hour. Recall cannot be measured this way, and the tool says so.

Every report states how many hours of video it covered and that the numbers describe THESE clips only.
"""
import argparse
import csv
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "ai-workers"))

VIDEO_EXT = (".mp4", ".mov", ".avi", ".mkv", ".webm", ".m4v", ".ogv")
NOTE = "These numbers describe only the clips you gave. They are not the accuracy you will see on your factory floor."


def scan(clips_dir, rule, fps, models_dir, yolox_path, out):
    import cv2
    from worker.extra_models import PpeSignalMonitor, VEHICLE_LABELS, load_extra_models
    from worker.safety_rules import NearMissMonitor
    detector = ppe = None
    if rule == "ppe_zone":
        ppe = load_extra_models(models_dir).ppe
        if ppe is None:
            sys.exit("PPE model not found in %s. Run: python3 scripts/fetch_models.py" % models_dir)
    else:
        from worker.inference import ONNXDetector
        if not os.path.isfile(yolox_path):
            sys.exit("COCO model not found: %s" % yolox_path)
        detector = ONNXDetector(yolox_path, conf_threshold=0.35)
    os.makedirs(os.path.join(out, "frames"), exist_ok=True)
    results = []
    names = sorted(f for f in os.listdir(clips_dir) if f.lower().endswith(VIDEO_EXT))
    if not names:
        sys.exit("no video files in %s" % clips_dir)
    for name in names:
        cap = cv2.VideoCapture(os.path.join(clips_dir, name))
        vfps = cap.get(cv2.CAP_PROP_FPS) or 25.0
        total = cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0
        step = max(int(round(vfps / fps)), 1)
        # one second of confirmation like the worker: the worker needs 3 looks in a row for PPE, a short hold for near miss
        pm = PpeSignalMonitor(confirm=3, cooldown_sec=30.0) if rule == "ppe_zone" else None
        nm = NearMissMonitor(cooldown_sec=30.0) if rule == "near_miss" else None
        signals, i, last_t = [], 0, 0.0
        while True:
            ok, frame = cap.read()
            if not ok:
                break
            if i % step == 0:
                t = i / vfps
                last_t = t
                h, w = frame.shape[:2]
                hit = None
                if pm is not None:
                    hit = pm.update(t, ppe.workers(frame))
                else:
                    dets = detector.detect(frame)
                    people = [(d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in dets if d.label.lower() == "person"]
                    veh = [(d.x1 / w, d.y1 / h, d.x2 / w, d.y2 / h) for d in dets if d.label.lower() in VEHICLE_LABELS]
                    hit = "near_miss" if nm.update(t, people, veh) else None
                if hit:
                    fn = "%s_%07.1f.jpg" % (os.path.splitext(name)[0], t)
                    cv2.imwrite(os.path.join(out, "frames", fn), frame)
                    signals.append({"t": round(t, 1), "what": hit, "frame": fn})
            i += 1
        cap.release()
        seconds = last_t  # what was really decoded (a cut-off file reports a longer length in its header)
        results.append({"clip": name, "seconds": round(seconds, 1), "signals": signals})
        print("%s: %.0fs looked at, %d signals" % (name, seconds, len(signals)))
    return results


def score_labels(results, labels, tol):
    tp = fp = fn = 0
    hours = 0.0
    rows = []
    for r in results:
        lab = labels.get(r["clip"])
        if lab is None:
            continue
        events = [float(x) for x in lab.get("events", [])]
        hours += r["seconds"] / 3600.0
        matched = set()
        for s in r["signals"]:
            hit = [k for k, e in enumerate(events) if 0 <= s["t"] - e <= tol or 0 <= e - s["t"] <= 2]
            if hit:
                matched.update(hit)
                tp += 1
            else:
                fp += 1
        fn += len(events) - len(matched)
        rows.append({"clip": r["clip"], "events": len(events), "signals": len(r["signals"]), "found": len(matched)})
    return {"mode": "labels", "true_alerts": tp, "false_alerts": fp, "missed_events": fn, "hours_scored": round(hours, 4),
            "precision": round(tp / (tp + fp), 3) if tp + fp else None,
            "recall": round((tp) / (tp + fn), 3) if tp + fn else None,
            "false_alerts_per_hour": round(fp / hours, 2) if hours else None, "per_clip": rows, "note": NOTE}


def write_review(results, out):
    with open(os.path.join(out, "review.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["clip", "seconds_in", "what", "frame", "verdict"])
        for r in results:
            for s in r["signals"]:
                w.writerow([r["clip"], s["t"], s["what"], s["frame"], ""])


def score_review(out):
    meta = json.load(open(os.path.join(out, "report.json")))
    hours = sum(c["seconds"] for c in meta["clips"]) / 3600.0
    y = n = blank = 0
    for row in csv.DictReader(open(os.path.join(out, "review.csv"))):
        v = (row["verdict"] or "").strip().lower()
        if v in ("y", "yes"):
            y += 1
        elif v in ("n", "no"):
            n += 1
        else:
            blank += 1
    res = {"mode": "review", "real_problems": y, "false_alerts": n, "not_yet_reviewed": blank, "hours_of_video": round(hours, 4),
           "precision": round(y / (y + n), 3) if y + n else None,
           "false_alerts_per_hour": round(n / hours, 2) if hours else None,
           "recall": "not measurable without labels: a missed event leaves no picture to review", "note": NOTE}
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--clips", required=True)
    r.add_argument("--rule", choices=["ppe_zone", "near_miss"], required=True)
    r.add_argument("--out", default="eval_out")
    r.add_argument("--fps", type=float, default=1.0)
    r.add_argument("--labels")
    r.add_argument("--tolerance", type=float, default=15.0)
    r.add_argument("--models", default=os.getenv("SHAWAF_MODELS_DIR") or "models")
    r.add_argument("--yolox", default=os.path.join(HERE, "..", "data", "models", "yolox_nano_fp32.onnx"))
    v = sub.add_parser("review")
    v.add_argument("--out", default="eval_out")
    a = ap.parse_args()
    if a.cmd == "review":
        print(json.dumps(score_review(a.out), indent=2))
        return 0
    os.makedirs(a.out, exist_ok=True)
    results = scan(a.clips, a.rule, a.fps, a.models, a.yolox, a.out)
    json.dump({"rule": a.rule, "fps": a.fps, "clips": results, "note": NOTE}, open(os.path.join(a.out, "report.json"), "w"), indent=2)
    write_review(results, a.out)
    if a.labels:
        res = score_labels(results, json.load(open(a.labels)), a.tolerance)
        json.dump(res, open(os.path.join(a.out, "scores.json"), "w"), indent=2)
        print(json.dumps(res, indent=2))
    else:
        print("\nNo labels given. Review %s/review.csv by eye, then run the review step." % a.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
