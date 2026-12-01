import numpy as np
from types import SimpleNamespace

from worker.rules import save_evidence_snapshot


def test_snapshot_marks_are_black_and_white_only(tmp_path):
    import cv2
    img = np.full((120, 160, 3), 128, np.uint8)  # grey scene: any colour in the result comes from the marks
    det = SimpleNamespace(x1=20, y1=20, x2=100, y2=100, label="person", confidence=0.9)
    path = save_evidence_snapshot(img, str(tmp_path), "a/b.jpg", [det], [(10, 10), (150, 10), (150, 110), (10, 110)])
    out = cv2.imread(path).astype(int)
    assert (out.max(axis=2) - out.min(axis=2)).max() <= 12  # JPEG noise only; a red or green mark is far above this
    assert out.max() > 240  # the white marks are really there


def test_clean_frame_is_saved_without_marks(tmp_path):
    import cv2
    from worker.rules import clean_frame_path
    img = np.full((120, 160, 3), 90, dtype=np.uint8)
    det = SimpleNamespace(x1=20, y1=20, x2=100, y2=100, label="person", confidence=0.9)
    path = save_evidence_snapshot(img, str(tmp_path), "a/b.jpg", [det], [(10, 10), (150, 10), (150, 110), (10, 110)])
    clean = cv2.imread(clean_frame_path(path))
    assert clean is not None and clean.shape == img.shape
    assert abs(int(clean.mean()) - 90) <= 2, "the clean frame must carry no boxes or zone"
    assert clean_frame_path("x/y/z.jpg") == "x/y/z.clean.jpg"
