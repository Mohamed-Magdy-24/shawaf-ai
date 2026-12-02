"""Decides whether a retrained model may replace the active one, swaps it, and rolls back.

    python -m shawaf_train.registry promote  --config configs/factory_v1.yaml     # candidate = the exported model
    python -m shawaf_train.registry rollback --config configs/factory_v1.yaml
    python -m shawaf_train.registry status   --config configs/factory_v1.yaml

Both models are scored on the same frozen test split by the same code the worker runs. The candidate replaces the
active model only if no compared class loses more than registry.max_class_drop of AP50, the mean AP50 of the compared
classes rises by at least registry.min_mean_gain, it is not slower than registry.max_speed_ratio, and every critical class
passes the recall and false-alarm limits on the site holdout (too few holdout boxes blocks). The replaced
model is kept under versions_dir with its report, and `rollback` puts the previous one back. The worker loads the model
at start, so restart it after a swap.
"""
import argparse
import json
import os
import shutil
import time
from typing import Callable, Dict, List, Tuple

from shawaf_train.config import load_config

CHECKPOINT = "checkpoint.pt"   # training weights of this model: archived and restored with it, so a retrain continues from what is live
MODEL_FILES = ("model.onnx", "model.json", "eval_report.json", "eval_report.md", CHECKPOINT)
HISTORY = "history.json"


def class_limits(rules: Dict, c: str) -> Tuple[float, float]:
    """(minimum recall, maximum false alarms per image) a critical class must meet on the holdout."""
    floor = rules.get("critical_min_recall_by_class", {}).get(c, rules["critical_min_recall"])
    return float(floor), float(rules["critical_max_false_alarms_per_image"])


def pick_operating_conf(sweep: Dict[str, Dict], rules: Dict):
    """The lowest swept confidence at which every critical class meets its recall floor and false-alarm limit
    with enough holdout boxes, or None. Lower is better: it keeps the most detections. Returned as (conf, stats)."""
    for key in sorted(sweep, key=float):
        stats = sweep[key]
        ok = all(c in stats and stats[c]["n_gt"] >= rules["critical_min_boxes"]
                 and stats[c]["recall"] >= class_limits(rules, c)[0]
                 and stats[c]["false_alarms_per_image"] <= class_limits(rules, c)[1] for c in rules.get("critical_classes", []))
        if ok:
            return float(key), stats
    return None


def critical_check(candidate: Dict, rules: Dict) -> str:
    """Empty when every critical class passes on the site holdout, otherwise the first reason it does not. A class with
    too few holdout boxes, or a missing holdout, blocks: absence of evidence is not a pass."""
    hold = candidate.get("holdout") or {}
    if candidate.get("holdout_leaked_images", 0) > 0:
        return f"{candidate['holdout_leaked_images']} holdout frames also appear in the training data: the holdout proves nothing until they are removed"
    for c in rules.get("critical_classes", []):
        h = hold.get(c)
        if h is None:
            return f"critical class {c} has no site holdout data: add a holdout folder before promoting"
        if h["n_gt"] < rules["critical_min_boxes"]:
            return f"critical class {c} has {h['n_gt']} holdout boxes, {rules['critical_min_boxes']} needed"
        floor = class_limits(rules, c)[0]
        if not h["recall"] >= floor:
            return f"critical class {c} recall {h['recall']:.3f} on the holdout is below {floor}"
        if not h["false_alarms_per_image"] <= rules["critical_max_false_alarms_per_image"]:
            return f"critical class {c} makes {h['false_alarms_per_image']:.3f} false alarms per holdout image (limit {rules['critical_max_false_alarms_per_image']})"
    return ""


def _beats_champion_at_operating_point(active: Dict, candidate: Dict, rules: Dict) -> str:
    """At the confidence picked for the candidate, no critical class may have lower recall or more false alarms per
    image than the model that is live now. Empty when it holds or the live model has no holdout sweep to compare with."""
    key = candidate.get("operating_conf")
    old = (active.get("holdout_sweep") or {}).get(f"{key:.2f}") if key is not None else None
    new = (candidate.get("holdout_sweep") or {}).get(f"{key:.2f}") if key is not None else None
    if key is None:
        return ""
    if rules.get("critical_classes") and (old is None or new is None):
        missing = "the live model" if old is None else "the candidate"
        return f"no holdout sweep entry at conf {key:.2f} for {missing}: the operating-point comparison cannot run, so the swap is blocked"
    if not old or not new:
        return ""
    for c in rules.get("critical_classes", []):
        if c in old and c in new:
            if new[c]["recall"] < old[c]["recall"]:
                return f"critical class {c} recall {new[c]['recall']:.3f} is below the live model's {old[c]['recall']:.3f} at conf {key:.2f}"
            if new[c]["false_alarms_per_image"] > old[c]["false_alarms_per_image"]:
                return f"critical class {c} false alarms {new[c]['false_alarms_per_image']:.3f} per image are above the live model's {old[c]['false_alarms_per_image']:.3f} at conf {key:.2f}"
    return ""


def compare(active: Dict, candidate: Dict, rules: Dict) -> Tuple[bool, str, Dict]:
    """Pure decision. Reports are evaluate() results. Returns (better, reason, numbers)."""
    blocked = critical_check(candidate, rules)
    if blocked:
        return False, blocked, {}
    beaten = _beats_champion_at_operating_point(active, candidate, rules)
    if beaten:
        return False, beaten, {}
    compared = []
    for c, cand in candidate["classes"].items():
        old = active["classes"].get(c)
        if old is None or cand["n_gt"] < rules["min_test_boxes"] or old["train_boxes"] == 0 or cand["train_boxes"] == 0:
            continue
        compared.append((c, old["ap50"], cand["ap50"]))
    if not compared:
        return False, "no class has enough test boxes and training data in both models to compare", {}
    deltas = {c: round(n - o, 4) for c, o, n in compared}
    mean_gain = sum(deltas.values()) / len(deltas)
    nums = {"compared_classes": deltas, "mean_ap50_gain": round(mean_gain, 4),
            "ap50_before": {c: round(o, 4) for c, o, _ in compared}, "ap50_after": {c: round(n, 4) for c, _, n in compared}}
    worst = min(deltas, key=deltas.get)
    if deltas[worst] < -rules["max_class_drop"]:
        return False, f"{worst} lost {-deltas[worst]:.3f} AP50 (limit {rules['max_class_drop']})", nums
    if mean_gain < rules["min_mean_gain"]:
        return False, f"mean AP50 gain {mean_gain:.4f} is below the required {rules['min_mean_gain']}", nums
    sp_old, sp_new = active.get("speed_cpu", {}).get("median_ms"), candidate.get("speed_cpu", {}).get("median_ms")
    if not sp_old or not sp_new:
        return False, "CPU latency is missing for one of the models: the speed gate cannot run, so the swap is blocked", nums
    if sp_new > sp_old * rules["max_speed_ratio"]:
        return False, f"slower: {sp_new:.1f} ms against {sp_old:.1f} ms", nums
    return True, f"mean AP50 +{mean_gain:.4f}, worst class {worst} {deltas[worst]:+.4f}", nums


def _has_model(d: str) -> bool:
    return all(os.path.isfile(os.path.join(d, f)) for f in ("model.onnx", "model.json"))


def _copy_model(src: str, dst: str) -> None:
    os.makedirs(dst, exist_ok=True)
    for f in MODEL_FILES:
        if os.path.isfile(os.path.join(src, f)):
            shutil.copy2(os.path.join(src, f), os.path.join(dst, f))


def _history(versions: str) -> List[Dict]:
    p = os.path.join(versions, HISTORY)
    if not os.path.isfile(p):
        return []
    with open(p, encoding="utf-8") as f:
        return json.load(f)


def _save_history(versions: str, h: List[Dict]) -> None:
    os.makedirs(versions, exist_ok=True)
    tmp = os.path.join(versions, HISTORY + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(h, f, indent=2)
    os.replace(tmp, os.path.join(versions, HISTORY))


def _install(src: str, active: str) -> None:
    """Replaces the active folder by renaming a fully written copy into place, so the worker never sees half a model."""
    staging, old = active + ".new", active + ".old"
    shutil.rmtree(staging, ignore_errors=True)
    shutil.rmtree(old, ignore_errors=True)
    _copy_model(src, staging)
    if os.path.isdir(active):
        os.replace(active, old)
    os.replace(staging, active)
    shutil.rmtree(old, ignore_errors=True)


def _archive(active: str, versions: str, why: str) -> str:
    vid = time.strftime("%Y%m%dT%H%M%S", time.gmtime())
    n = 0
    while os.path.isdir(os.path.join(versions, vid)):
        n += 1
        vid = f"{vid.split('-')[0]}-{n}"
    _copy_model(active, os.path.join(versions, vid))
    h = _history(versions)
    h.append({"id": vid, "archived_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "why": why})
    _save_history(versions, h)
    return vid


def _prune(versions: str, keep: int) -> None:
    h = _history(versions)
    for e in h[:-keep] if keep > 0 else []:
        shutil.rmtree(os.path.join(versions, e["id"]), ignore_errors=True)
    _save_history(versions, h[-keep:] if keep > 0 else h)


def promote(cfg: Dict, evaluator: Callable[[str], Dict], candidate_dir: str = "") -> Dict:
    """Scores both models and swaps when the candidate is better. `evaluator(dir)` returns an evaluate() report."""
    r = cfg["registry"]
    active, versions = r["active_dir"], r["versions_dir"]
    candidate_dir = candidate_dir or cfg["export"]["out_dir"]
    if not _has_model(candidate_dir):
        raise SystemExit(f"no candidate model in {candidate_dir}: run train and export first")
    cand_rep = evaluator(candidate_dir)
    if not _has_model(active):
        blocked = critical_check(cand_rep, r)
        if blocked:
            return {"promoted": False, "reason": blocked}
        _install(candidate_dir, active)
        return {"promoted": True, "reason": "no active model yet, candidate installed", "candidate_classes": len(cand_rep.get("classes", {}))}
    act_rep = evaluator(active)
    better, reason, nums = compare(act_rep, cand_rep, r)
    out = {"promoted": better, "reason": reason, **nums}
    if better:
        vid = _archive(active, versions, "replaced by a better model: " + reason)
        _install(candidate_dir, active)
        _prune(versions, int(r["keep_versions"]))
        out["archived_as"] = vid
    return out


def rollback(cfg: Dict) -> Dict:
    """Puts the most recently replaced model back. The model being removed is archived, so a second rollback undoes the first."""
    r = cfg["registry"]
    active, versions = r["active_dir"], r["versions_dir"]
    h = _history(versions)
    if not h:
        raise SystemExit("nothing to roll back to: no earlier model is archived")
    prev = h[-1]
    prev_dir = os.path.join(versions, prev["id"])
    if not _has_model(prev_dir):
        raise SystemExit(f"archived model {prev['id']} is missing its files")
    h = h[:-1]
    _save_history(versions, h)
    removed = _archive(active, versions, f"removed by rollback to {prev['id']}") if _has_model(active) else ""
    _install(prev_dir, active)
    shutil.rmtree(prev_dir, ignore_errors=True)
    return {"restored": prev["id"], "archived_current_as": removed}


def status(cfg: Dict) -> Dict:
    r = cfg["registry"]
    meta = {}
    p = os.path.join(r["active_dir"], "model.json")
    if os.path.isfile(p):
        with open(p, encoding="utf-8") as f:
            m = json.load(f)
        meta = {"name": m.get("name"), "sha256": m.get("onnx_sha256"), "class_status": m.get("class_status")}
    return {"active": meta, "archived_versions": _history(r["versions_dir"])}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["promote", "rollback", "status"])
    ap.add_argument("--config", required=True)
    ap.add_argument("--candidate", default="")
    a = ap.parse_args()
    cfg = load_config(a.config)
    if a.action == "promote":
        from shawaf_train.evaluate import evaluate
        res = promote(cfg, lambda d: evaluate(cfg, d, write=False), a.candidate)
    elif a.action == "rollback":
        res = rollback(cfg)
    else:
        res = status(cfg)
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
