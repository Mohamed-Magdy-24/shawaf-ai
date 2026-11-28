import numpy as np

from shawaf_train.metrics import average_precision, evaluate_class, iou


def test_iou_basic():
    assert iou((0, 0, 10, 10), (0, 0, 10, 10)) == 1.0
    assert iou((0, 0, 10, 10), (20, 20, 30, 30)) == 0.0
    assert abs(iou((0, 0, 10, 10), (5, 0, 15, 10)) - 1 / 3) < 1e-9


def test_ap_perfect_and_empty():
    assert average_precision(np.array([1, 1, 1]), 3) == 1.0
    assert average_precision(np.array([]), 3) == 0.0
    assert average_precision(np.array([1]), 0) != average_precision(np.array([1]), 0)   # nan: nothing to score


def test_ap_penalises_a_false_alarm_ranked_first():
    assert average_precision(np.array([0, 1]), 1) == 0.5


def test_evaluate_class_precision_recall_at_operating_point():
    box = (0, 0, 10, 10)
    imgs = [([(0.9, box)], [box]), ([(0.8, (50, 50, 60, 60))], [box]), ([(0.1, box)], [box])]
    r = evaluate_class(imgs, conf=0.25, iou_op=0.5)
    assert r["n_gt"] == 3
    assert r["precision"] == 0.5 and abs(r["recall"] - 1 / 3) < 1e-9   # the 0.1 hit is below the operating point
    assert r["ap50"] > 0
