import json, os, subprocess, sys
import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODEL = os.path.join(os.path.dirname(ROOT), "data", "models", "yolox_nano_fp32.onnx")


@pytest.mark.skipif(not os.path.exists(MODEL), reason="model file not present")
def test_probe_runs_and_recommends_at_least_one_camera():
    out = subprocess.run([sys.executable, "bench/capacity_probe.py", "--model", MODEL, "--fps", "2",
                          "--seconds", "1.5", "--max", "2", "--width", "640", "--height", "360"],
                         cwd=ROOT, capture_output=True, text=True, timeout=120)
    assert out.returncode == 0, out.stderr[-500:]
    data = json.loads(out.stdout.strip().splitlines()[-1])
    assert data["measured_cameras"] >= 1 and data["recommended"] >= 1
    assert data["provider"].endswith("ExecutionProvider")
    assert data["rows"][0]["cameras"] == 1


def test_probe_stops_when_a_camera_falls_behind(monkeypatch):
    # An impossible frame rate must stop the search at the first step and still recommend 1.
    if not os.path.exists(MODEL):
        pytest.skip("model file not present")
    out = subprocess.run([sys.executable, "bench/capacity_probe.py", "--model", MODEL, "--fps", "500",
                          "--seconds", "1", "--max", "4", "--width", "640", "--height", "360"],
                         cwd=ROOT, capture_output=True, text=True, timeout=120)
    data = json.loads(out.stdout.strip().splitlines()[-1])
    assert data["measured_cameras"] == 0 and data["recommended"] == 1
    assert len(data["rows"]) == 1 and data["rows"][0]["ok"] is False
