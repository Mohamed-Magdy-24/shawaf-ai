#!/usr/bin/env python3
"""Measures the safety rules on labelled tracks, so a claim about accuracy always comes with the data behind it.

Input (JSON): {"source": "real" | "synthetic", "rule": "fall", "clips": [
    {"name": "...", "fps": 5, "frames": [{"t": 0.0, "people": {"1": [x1, y1, x2, y2]}}, ...], "events": [<seconds>, ...]}]}
A detection counts as correct when it falls within `--tolerance` seconds after a labelled event.
Without a file it runs the built-in synthetic clips, and says in the output that they are synthetic and prove nothing about real falls.

    python3 scripts/eval_safety.py [labelled.json] [--tolerance 6]
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "ai-workers"))
from worker.safety_rules import FallDetector  # noqa: E402

STAND, LYING = [0.40, 0.20, 0.48, 0.60], [0.35, 0.50, 0.60, 0.60]


def synthetic():
    def clip(name, plan, events):
        frames, t = [], 0.0
        for secs, box in plan:
            for _ in range(int(secs * 5)):
                frames.append({"t": round(t, 2), "people": {"1": box}})
                t += 0.2
        return {"name": name, "fps": 5, "frames": frames, "events": events}
    return {"source": "synthetic", "rule": "fall", "clips": [
        clip("falls and stays down", [(5, STAND), (8, LYING)], [5.0]),
        clip("walks the whole time", [(15, STAND)], []),
        clip("bends and gets up", [(5, STAND), (1.5, LYING), (5, STAND)], []),
        clip("lying on a bench from the start", [(15, LYING)], []),
    ]}


def run(data, tolerance):
    tp = fp = fn = 0
    rows = []
    for c in data["clips"]:
        det, fired = FallDetector(), []
        for f in c["frames"]:
            for _ in det.update(f["t"], {int(k): tuple(v) for k, v in f["people"].items()}):
                fired.append(f["t"])
        hit = set()
        c_tp = c_fp = 0
        for t in fired:
            m = [i for i, e in enumerate(c["events"]) if 0 <= t - e <= tolerance and i not in hit]
            if m:
                hit.add(m[0])
                c_tp += 1
            else:
                c_fp += 1
        c_fn = len(c["events"]) - len(hit)
        tp, fp, fn = tp + c_tp, fp + c_fp, fn + c_fn
        rows.append((c["name"], len(c["events"]), len(fired), c_tp, c_fp, c_fn))
    return tp, fp, fn, rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file", nargs="?")
    ap.add_argument("--tolerance", type=float, default=6.0)
    a = ap.parse_args()
    data = json.load(open(a.file)) if a.file else synthetic()
    tp, fp, fn, rows = run(data, a.tolerance)
    print(f"rule={data['rule']} source={data['source']} clips={len(data['clips'])}")
    for r in rows:
        print("  %-36s events=%d fired=%d correct=%d false=%d missed=%d" % r)
    prec = tp / (tp + fp) if tp + fp else float("nan")
    rec = tp / (tp + fn) if tp + fn else float("nan")
    print(f"correct={tp} false_alarms={fp} missed={fn} precision={prec:.2f} recall={rec:.2f}")
    if data["source"] != "real":
        print("NOTE: these clips are synthetic. This only checks the rule does what it says; it says nothing about real falls.")
    return 0 if (fp == 0 and fn == 0) or data["source"] == "real" else 1


if __name__ == "__main__":
    sys.exit(main())
