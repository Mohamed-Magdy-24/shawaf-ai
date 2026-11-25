import subprocess, sys
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "check_no_biometrics.py"


def run(*files):
    return subprocess.run([sys.executable, str(SCRIPT), "--files", *files], capture_output=True, text=True)


def test_blocks_enrolment_and_face_images_embeddings_and_weights():
    for f in ["data/enrollment/a.jpg", "uploads/employee-photos/EMP1/1.png", "x/faces/me.JPG",
              "data/gallery/e.npy", "models/auraface.onnx", "assets/faces/p.png"]:
        r = run(f)
        assert r.returncode == 1 and "BIOMETRIC" in r.stdout, f


def test_allows_normal_files():
    r = run("docs/ui-screenshots/light.png", "backend/main.go", "ai-workers/worker/face_engine.py",
            "mobile-app/lib/features/employees/presentation/widgets/employee_photo.dart", "data/models/yolox_nano_fp32.onnx")
    assert r.returncode == 0, r.stdout


def test_repository_itself_is_clean():
    r = subprocess.run([sys.executable, str(SCRIPT)], capture_output=True, text=True, cwd=str(SCRIPT.parents[1]))
    assert r.returncode == 0, r.stdout
