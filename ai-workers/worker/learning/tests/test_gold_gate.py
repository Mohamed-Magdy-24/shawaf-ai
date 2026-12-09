"""The gold gate: matching arithmetic, the verdict rule (mirrored from
the backend's ports.GateCheck), and the CLI's dry-run behaviour."""

import json

import pytest

from worker.learning import gold_gate
from worker.learning.gold_gate import (
    CLASS_NAMES,
    SAFETY_CLASSES,
    evaluate,
    gate_classes,
    gate_verdict,
    main,
)


def box(cls, x0=0.0, y0=0.0, x1=0.5, y1=0.5, conf=0.9):
    return [cls, x0, y0, x1, y1, conf]


def cls_id(name):
    return CLASS_NAMES.index(name)


def test_evaluate_counts_tp_fp_fn_per_class():
    ref = {"a.jpg": [box(cls_id("person_no_mask")), box(cls_id("carton_intact"))]}
    preds = {
        "a.jpg": [
            box(cls_id("person_no_mask")),                    # TP
            box(cls_id("person_no_mask"), 0.6, 0.6, 0.9, 0.9),  # FP (no overlap)
            # carton missed -> FN
        ]
    }
    metrics = {m["class"]: m for m in evaluate(ref, preds)}
    mask = metrics["person_no_mask"]
    assert (mask["tp"], mask["fp"], mask["fn"]) == (1, 1, 0)
    assert mask["precision"] == 0.5 and mask["recall"] == 1.0
    assert mask["safety"] is True
    carton = metrics["carton_intact"]
    assert (carton["tp"], carton["fp"], carton["fn"]) == (0, 0, 1)
    assert carton["precision"] is None and carton["recall"] == 0.0
    # A class never seen anywhere reports no fabricated number.
    assert metrics["forklift"]["precision"] is None
    assert metrics["forklift"]["recall"] is None


def test_evaluate_matching_is_greedy_by_confidence():
    # Two predictions chase one reference box; the confident one wins it,
    # the other is a false positive — eval_gold's exact semantics.
    ref = {"a.jpg": [box(cls_id("bag"))]}
    preds = {"a.jpg": [box(cls_id("bag"), conf=0.4), box(cls_id("bag"), conf=0.95)]}
    metrics = {m["class"]: m for m in evaluate(ref, preds)}
    assert (metrics["bag"]["tp"], metrics["bag"]["fp"], metrics["bag"]["fn"]) == (1, 1, 0)


def _trio(p, r, **overrides):
    out = []
    for name in SAFETY_CLASSES:
        pp, rr = overrides.get(name, (p, r))
        out.append({"class": name, "safety": True, "precision": pp, "recall": rr})
    return out


def test_gate_verdict_win_tie_and_regression():
    prod = _trio(0.90, 0.80)
    win = _trio(0.90, 0.80, person_no_mask=(0.93, 0.80))
    assert gate_verdict(win, prod)["passed"] is True
    assert gate_verdict(_trio(0.90, 0.80), prod)["passed"] is False  # tie is not a win
    regressed = _trio(0.90, 0.80, person_smoking=(0.99, 0.70))
    assert gate_verdict(regressed, prod)["passed"] is False


def test_gate_verdict_missing_and_incomplete_safety_classes_fail():
    prod = _trio(0.90, 0.80)
    missing = [m for m in _trio(0.95, 0.95) if m["class"] != "person_no_hairnet"]
    assert gate_verdict(missing, prod)["passed"] is False
    incomplete = _trio(0.95, 0.95, person_no_mask=(None, 0.95))
    assert gate_verdict(incomplete, prod)["passed"] is False
    # Production never recorded a baseline for one class: fail, don't guess.
    prod_missing = [m for m in prod if m["class"] != "person_smoking"]
    assert gate_verdict(_trio(0.95, 0.95), prod_missing)["passed"] is False


def test_gate_verdict_bootstrap():
    assert gate_verdict(_trio(0.9, 0.8), None)["passed"] is True
    incomplete = _trio(0.9, 0.8, person_smoking=(0.9, None))
    assert gate_verdict(incomplete, None)["passed"] is False
    assert gate_verdict([], None)["passed"] is False


def test_gate_classes_always_carries_safety_classes():
    metrics = evaluate({}, {})  # an empty gold run: nothing seen at all
    classes = gate_classes(metrics)
    names = {c["class"] for c in classes}
    assert names == set(SAFETY_CLASSES)
    for c in classes:
        assert c["precision"] is None and c["recall"] is None


def test_submit_uses_the_gate_path_and_returns_server_verdict():
    seen = {}

    def fake_post(url, token, payload):
        seen.update(url=url, token=token, payload=payload)
        return {"passed": True}

    # _post_json is the transport; swap it out via submit's internals by
    # monkeypatching the module-level helper.
    original = gold_gate._post_json
    gold_gate._post_json = fake_post
    try:
        answer = gold_gate.submit_gate_evaluation(
            "http://edged:8080/", "tok", "v12", [{"class": "person_no_mask", "safety": True, "precision": 0.9, "recall": 0.9}],
        )
    finally:
        gold_gate._post_json = original
    assert answer == {"passed": True}
    assert seen["url"] == "http://edged:8080" + gold_gate.GATE_PATH
    assert seen["payload"]["candidate_version"] == "v12"


def _write(tmp_path, name, data):
    path = tmp_path / name
    path.write_text(json.dumps(data), encoding="utf-8")
    return str(path)


def test_cli_dry_run_pass_and_refusal_exit_codes(tmp_path, capsys):
    ref = {"a.jpg": [box(cls_id(name)) for name in SAFETY_CLASSES]}
    perfect = {"a.jpg": [box(cls_id(name)) for name in SAFETY_CLASSES]}
    empty = {"a.jpg": []}
    ref_path = _write(tmp_path, "ref.json", ref)
    preds_path = _write(tmp_path, "preds.json", perfect)
    empty_path = _write(tmp_path, "empty.json", empty)

    # Bootstrap (no production metrics): a perfect candidate passes.
    code = main(["--gold-ref", ref_path, "--candidate-preds", preds_path,
                 "--candidate-version", "v1", "--dry-run"])
    assert code == 0
    report = json.loads(capsys.readouterr().out)
    assert report["local_verdict"]["passed"] is True

    # Against a perfect production baseline, the same candidate only ties.
    prod_path = _write(tmp_path, "prod.json", [
        {"class": name, "safety": True, "precision": 1.0, "recall": 1.0} for name in SAFETY_CLASSES
    ])
    code = main(["--gold-ref", ref_path, "--candidate-preds", preds_path,
                 "--candidate-version", "v2", "--production-metrics", prod_path, "--dry-run"])
    assert code == 2

    # A candidate that finds nothing fails even a bootstrap gate
    # (its safety recalls are zero, not missing — still a refusal).
    code = main(["--gold-ref", ref_path, "--candidate-preds", empty_path,
                 "--candidate-version", "v3", "--dry-run"])
    assert code == 2


def test_cli_missing_inputs_is_an_error(tmp_path, capsys):
    ref_path = _write(tmp_path, "ref.json", {})
    code = main(["--gold-ref", ref_path, "--candidate-version", "v1", "--dry-run",
                 "--candidate-preds", str(tmp_path / "nope.json")])
    assert code == 1
    assert "error" in capsys.readouterr().err


def test_cli_refuses_to_submit_without_token(tmp_path, capsys, monkeypatch):
    monkeypatch.delenv("EDGE_SERVICE_TOKEN", raising=False)
    monkeypatch.delenv("WORKER_TOKEN", raising=False)
    ref_path = _write(tmp_path, "ref.json", {})
    preds_path = _write(tmp_path, "preds.json", {})
    code = main(["--gold-ref", ref_path, "--candidate-preds", preds_path,
                 "--candidate-version", "v1", "--api-base", "http://edged:8080", "--token", ""])
    assert code == 1
