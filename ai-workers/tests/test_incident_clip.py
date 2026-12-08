import os, shutil, subprocess
import cv2, numpy as np, pytest
from worker.incident_clip import IncidentClips

pytestmark = pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="ffmpeg not installed")


def make_clip(path, w, h, color, frames=10):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    wr = cv2.VideoWriter(path, cv2.VideoWriter_fourcc(*"mp4v"), 5, (w, h))
    for _ in range(frames):
        wr.write(np.full((h, w, 3), color, np.uint8))
    wr.release()


def frames(path):
    c = cv2.VideoCapture(path); n = int(c.get(cv2.CAP_PROP_FRAME_COUNT)); c.release(); return n


def test_segments_from_two_cameras_become_one_clip_in_time_order(tmp_path):
    ic = IncidentClips(str(tmp_path))
    a = ic.segment_rel("s", "u1", "cam1", 0); b = ic.segment_rel("s", "u1", "cam2", 0)
    make_clip(str(tmp_path / a), 320, 240, (0, 0, 255)); make_clip(str(tmp_path / b), 640, 360, (255, 0, 0), 15)
    ic.add("u1", "cam1", a); ic.add("u1", "cam2", b)
    rel = ic.assemble("s", "u1")
    assert rel == "s/incidents/u1/incident.mp4"
    out = str(tmp_path / rel)
    assert frames(out) >= 24  # 10 + 15, allowing for encoder rounding
    cap = cv2.VideoCapture(out); ok, f = cap.read(); assert ok and f.shape[:2] == (240, 320)
    assert f[120, 160, 2] > 150  # first segment (red) comes first


def test_nothing_to_join_returns_empty(tmp_path):
    ic = IncidentClips(str(tmp_path)); ic.add("u2", "cam1", "s/incidents/u2/missing.mp4")
    assert ic.assemble("s", "u2") == ""


def test_segment_rel_rejects_traversal_ids(tmp_path):
    # Site/camera ids are interpolated into the segment path verbatim and
    # neither is otherwise constrained: a separator or '..' would place
    # the segment outside the clip base directory.
    ic = IncidentClips(str(tmp_path))
    for site_id, uid, camera in (
        ("../s", "u1", "cam1"), ("s", "../u1", "cam1"), ("s", "u1", "../../cam"),
        ("s", "u1", "a/b"), ("", "u1", "cam1"),
    ):
        with pytest.raises(ValueError):
            ic.segment_rel(site_id, uid, camera, 0)
    with pytest.raises(ValueError):
        ic.assemble("../s", "u1")
