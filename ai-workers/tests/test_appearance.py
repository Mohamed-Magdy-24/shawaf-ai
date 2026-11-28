import os

import numpy as np
import pytest

from worker.appearance import ColourEmbedder, FusedEmbedder, OnnxReidEmbedder, create_embedder
from worker.identity import IdentityConfig, IdentityCoordinator, IdentityFlags, Gallery, JourneyLinker
from worker.iou_tracker import IoUTracker

MODEL = os.path.join(os.path.dirname(__file__), "..", "..", "data", "models", "reid", "osnet_x0_25_msmt17.onnx")


def person(top, bottom, h=160, w=60):
    img = np.zeros((h, w, 3), np.uint8)
    img[: h // 2] = top
    img[h // 2:] = bottom
    return img


ORANGE, NAVY, GREY = (0, 110, 255), (120, 40, 20), (128, 128, 128)


def test_missing_model_file_falls_back_to_colour():
    assert isinstance(create_embedder("/no/such/file.onnx"), ColourEmbedder)
    assert isinstance(create_embedder(""), ColourEmbedder)


def test_corrupt_model_file_falls_back_to_colour(tmp_path):
    bad = tmp_path / "bad.onnx"
    bad.write_bytes(b"not a model")
    assert isinstance(create_embedder(str(bad)), ColourEmbedder)


@pytest.mark.skipif(not os.path.isfile(MODEL), reason="re-identification model not present")
def test_onnx_embedder_is_unit_length_and_separates_clothing():
    emb = create_embedder(MODEL)
    assert isinstance(emb, FusedEmbedder)
    a, a2, b = emb.embed(person(ORANGE, NAVY)), emb.embed(person(ORANGE, NAVY)), emb.embed(person(NAVY, GREY))
    assert abs(float(np.linalg.norm(a)) - 1.0) < 1e-3
    assert float(a @ a2) > emb.default_threshold > float(a @ b)


@pytest.mark.skipif(not os.path.isfile(MODEL), reason="re-identification model not present")
def test_onnx_adapter_alone_gives_a_512_vector():
    v = OnnxReidEmbedder(MODEL).embed(person(ORANGE, NAVY))
    assert v.shape == (512,)


def test_person_is_matched_on_the_next_camera_inside_the_window_only():
    cfg = IdentityConfig(reid_threshold=0.8, journey_gap_sec=600, journey_exit_sec=30)
    emb = ColourEmbedder()
    lk = JourneyLinker(cfg)
    a = lk.observe("camA", 1, emb.embed(person(ORANGE, NAVY)), 0)
    inside = lk.observe("camB", 5, emb.embed(person(ORANGE, NAVY)), 590)
    assert inside == a, "9 min 50 s later is inside the 10 minute window"
    lk2 = JourneyLinker(cfg)
    a2 = lk2.observe("camA", 1, emb.embed(person(ORANGE, NAVY)), 0)
    outside = lk2.observe("camB", 5, emb.embed(person(ORANGE, NAVY)), 601)
    assert outside != a2, "after the window the person gets a new identity"


def test_window_is_changeable_at_runtime():
    coord = IdentityCoordinator(IdentityFlags(cross_camera_linking=True), Gallery(), None, IdentityConfig(journey_gap_sec=600))
    coord.set_match_window(120)
    assert coord.cfg.journey_gap_sec == 120.0


def test_journey_is_forgotten_after_the_window_not_before():
    cfg = IdentityConfig(journey_gap_sec=600, journey_exit_sec=30)
    lk = JourneyLinker(cfg)
    lk.observe("camA", 1, ColourEmbedder().embed(person(ORANGE, NAVY)), 0)
    assert lk.expire(300) == []
    assert len(lk.expire(601)) == 1


def test_different_clothing_is_never_merged():
    cfg = IdentityConfig(reid_threshold=0.8, journey_gap_sec=600)
    emb = ColourEmbedder()
    lk = JourneyLinker(cfg)
    a = lk.observe("camA", 1, emb.embed(person(ORANGE, NAVY)), 0)
    b = lk.observe("camB", 1, emb.embed(person(GREY, NAVY)), 5)
    assert a != b


def test_track_survives_a_gap_up_to_the_hold_and_not_beyond():
    class D:
        def __init__(self, box): self.x1, self.y1, self.x2, self.y2 = box; self.track_id = 0
    tr = IoUTracker(max_missed=3)
    first = tr.update([D((10, 10, 50, 120))])[0].track_id
    for _ in range(3):
        tr.update([])
    assert tr.update([D((12, 10, 52, 120))])[0].track_id == first
    tr2 = IoUTracker(max_missed=3)
    first2 = tr2.update([D((10, 10, 50, 120))])[0].track_id
    for _ in range(4):
        tr2.update([])
    assert tr2.update([D((12, 10, 52, 120))])[0].track_id != first2
