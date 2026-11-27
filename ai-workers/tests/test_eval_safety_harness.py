import importlib.util
import pathlib

spec = importlib.util.spec_from_file_location("eval_safety", pathlib.Path(__file__).resolve().parents[2] / "scripts" / "eval_safety.py")
ev = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ev)


def test_harness_scores_the_synthetic_clips_and_flags_them_as_synthetic():
    data = ev.synthetic()
    tp, fp, fn, rows = ev.run(data, 6.0)
    assert (tp, fp, fn) == (1, 0, 0) and len(rows) == 4 and data["source"] == "synthetic"


def test_harness_counts_misses_and_false_alarms():
    data = ev.synthetic()
    data["clips"][1]["events"] = [3.0]          # label a fall in the clip where nobody falls: a miss
    tp, fp, fn, _ = ev.run(data, 6.0)
    assert fn == 1
    data = ev.synthetic()
    data["clips"][0]["events"] = []             # remove the label: the detection becomes a false alarm
    tp, fp, fn, _ = ev.run(data, 6.0)
    assert fp == 1 and tp == 0
