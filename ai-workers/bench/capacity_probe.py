"""Measured camera capacity for THIS machine.

Runs N cameras at once (decode + detection, paced at the target frame rate) for a few seconds each,
raising N until a camera falls behind. Prints how many cameras this machine really holds and the
value to put in WORKER_MAX_PIPELINES. Uses the CUDA provider when onnxruntime-gpu finds a GPU,
otherwise the CPU. No camera and no database needed.

  python bench/capacity_probe.py --model /app/models/yolox_nano_fp32.onnx --fps 5 --seconds 8 --max 16
Exit code 0 always when the probe ran; the JSON line at the end is machine readable.
"""
import argparse, json, os, sys, tempfile, threading, time
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def make_clip(path, w, h, frames=60):
    import cv2
    vw = cv2.VideoWriter(path, cv2.VideoWriter_fourcc(*"mp4v"), 15, (w, h))
    rng = np.random.default_rng(1)
    base = rng.integers(0, 255, (h, w, 3), dtype=np.uint8)
    for i in range(frames):
        vw.write(np.roll(base, i * 7, axis=1))
    vw.release()


def stream(detector, clip, fps, seconds, out):
    import cv2
    cap = cv2.VideoCapture(clip)
    period = 1.0 / fps
    lat, done = [], 0
    end = time.perf_counter() + seconds
    nxt = time.perf_counter()
    while time.perf_counter() < end:
        t0 = time.perf_counter()
        ok, frame = cap.read()
        if not ok:
            cap.set(cv2.CAP_PROP_POS_FRAMES, 0)
            continue
        detector.detect(frame)
        lat.append((time.perf_counter() - t0) * 1000)
        done += 1
        nxt += period
        sleep = nxt - time.perf_counter()
        if sleep > 0:
            time.sleep(sleep)
        else:
            nxt = time.perf_counter()  # behind: do not build a backlog
    out.append({"fps": done / seconds, "p95_ms": float(np.percentile(lat, 95)) if lat else 1e9})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--fps", type=float, default=5.0, help="frames per second each camera needs")
    ap.add_argument("--seconds", type=float, default=8.0)
    ap.add_argument("--max", type=int, default=16)
    ap.add_argument("--width", type=int, default=1280)
    ap.add_argument("--height", type=int, default=720)
    a = ap.parse_args()
    from worker.detector import OnnxDetector
    det = OnnxDetector(a.model)
    provider = det.session.get_providers()[0]
    clip = os.path.join(tempfile.mkdtemp(), "probe.mp4")
    make_clip(clip, a.width, a.height)
    frame = np.zeros((a.height, a.width, 3), np.uint8)
    for _ in range(3):
        det.detect(frame)
    held, rows = 0, []
    for n in range(1, a.max + 1):
        out = []
        ts = [threading.Thread(target=stream, args=(det, clip, a.fps, a.seconds, out)) for _ in range(n)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        worst_fps = min(o["fps"] for o in out)
        worst_p95 = max(o["p95_ms"] for o in out)
        ok = worst_fps >= 0.9 * a.fps and worst_p95 <= 1000.0 / a.fps
        rows.append({"cameras": n, "worst_fps": round(worst_fps, 2), "worst_p95_ms": round(worst_p95, 1), "ok": ok})
        print(f"{n:>2} camera(s): slowest camera {worst_fps:5.2f} fps, p95 {worst_p95:7.1f} ms -> {'OK' if ok else 'TOO SLOW'}")
        if not ok:
            break
        held = n
    safe = max(1, int(held * 0.75)) if held > 1 else max(held, 1)
    print(f"\nProvider: {provider} ({'GPU' if 'CUDA' in provider else 'CPU'}); target {a.fps} fps per camera at {a.width}x{a.height}")
    print(f"Measured: this machine keeps up with {held} camera(s).")
    print(f"Recommended WORKER_MAX_PIPELINES={safe} (25% headroom for the app, database and video)")
    print(json.dumps({"provider": provider, "measured_cameras": held, "recommended": safe, "rows": rows}))


if __name__ == "__main__":
    main()
