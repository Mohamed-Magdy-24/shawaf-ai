import subprocess, sys
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "check_no_biometrics.py"


def run(*files):
    return subprocess.run([sys.executable, str(SCRIPT), "--files", *files], capture_output=True, text=True)


def run_in(root, *files):
    return subprocess.run(
        [sys.executable, str(SCRIPT), "--files", *files],
        capture_output=True, text=True, cwd=str(root),
    )


def test_blocks_enrolment_and_face_images_embeddings_and_weights():
    for f in ["data/enrollment/a.jpg", "uploads/employee-photos/EMP1/1.png", "x/faces/me.JPG",
              "data/gallery/e.npy", "models/auraface.onnx", "assets/faces/p.png"]:
        r = run(f)
        assert r.returncode == 1 and "BIOMETRIC" in r.stdout, f


def test_allows_normal_files():
    r = run("docs/ui-screenshots/light.png", "backend/main.go", "ai-workers/worker/face_engine.py",
            "mobile-app/lib/features/employees/presentation/widgets/employee_photo.dart", "data/models/yolox_nano_fp32.onnx")
    assert r.returncode == 0, r.stdout


def test_governed_registry_path_may_identify_faces(tmp_path):
    # The governed path (worker/persons/, the backend's sealed-embedding
    # code, the grandfathered engine) may contain identification code.
    governed = tmp_path / "ai-workers" / "worker" / "persons" / "face_embedder.py"
    governed.parent.mkdir(parents=True)
    governed.write_text("from worker.face_engine import FaceEngine  # auraface\n", encoding="utf-8")
    backend = tmp_path / "backend" / "internal" / "crypto" / "person_embedding.go"
    backend.parent.mkdir(parents=True)
    backend.write_text("package crypto // face_embedding sealing\n", encoding="utf-8")
    r = run_in(tmp_path, "ai-workers/worker/persons/face_embedder.py",
               "backend/internal/crypto/person_embedding.go")
    assert r.returncode == 0, r.stdout


def test_face_identification_outside_the_governed_path_fails(tmp_path):
    rogue = tmp_path / "ai-workers" / "worker" / "sneaky.py"
    rogue.parent.mkdir(parents=True)
    rogue.write_text("MODEL = 'auraface.onnx'  # identify_face\n", encoding="utf-8")
    r = run_in(tmp_path, "ai-workers/worker/sneaky.py")
    assert r.returncode == 1 and "governed registry path" in r.stdout


def test_biometric_material_stays_out_even_on_the_governed_path():
    # The governed path governs CODE, not material: photos, embedding
    # stores and model weights never enter git anywhere.
    for f in ["ai-workers/worker/persons/yunet.onnx",
              "ai-workers/worker/persons/enrolment.jpg"]:
        r = run(f)
        assert r.returncode == 1 and "BIOMETRIC" in r.stdout, f


def test_repository_itself_is_clean():
    r = subprocess.run([sys.executable, str(SCRIPT)], capture_output=True, text=True, cwd=str(SCRIPT.parents[1]))
    assert r.returncode == 0, r.stdout
