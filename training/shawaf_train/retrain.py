"""One full improvement cycle: feedback in, candidate trained, candidate compared with the live model, swap or keep.

    python -m shawaf_train.retrain --config configs/factory_v1.yaml [--zip export.zip | --base-url URL --site ID]
                                   [--skip-ingest] [--promote] [--resume]

Steps: ingest operator feedback -> prepare the merged dataset (the test split never changes) -> train (continuing from
the live model's checkpoint when there is one) -> export -> evaluate. By default it stops there: the candidate is
trained and scored and the report says whether it WOULD be promoted. The live model changes only when a person runs it
with --promote. Never put --promote in a scheduled job. Ingest only fills to_label, so a scheduled run trains on
frames a person has already approved into reviewed.
Prints one JSON report and exits 0 whether or not the candidate won; the report says what happened.
"""
import argparse
import json
import os
import shutil
from typing import Callable, Dict, Optional

from shawaf_train.config import load_config
from shawaf_train.registry import CHECKPOINT, compare, critical_check, promote


def cycle(cfg: Dict, steps: Dict[str, Callable], promote_it: bool = False) -> Dict:
    """`steps` holds ingest/prepare/train/export/evaluate callables, so the order and the decision are testable without torch."""
    report: Dict = {}
    active = cfg["registry"]["active_dir"]
    if steps.get("ingest"):
        report["feedback"] = steps["ingest"]()
    report["dataset"] = steps["prepare"]()
    warm = os.path.join(active, CHECKPOINT)
    report["warm_start"] = os.path.isfile(warm)
    last = steps["train"](warm if report["warm_start"] else "")
    out_dir = cfg["export"]["out_dir"]
    steps["export"](last)
    shutil.copy2(last, os.path.join(out_dir, CHECKPOINT))
    cache: Dict[str, Dict] = {}

    def score(d: str) -> Dict:
        if d not in cache:
            cache[d] = steps["evaluate"](d)
        return cache[d]
    if not promote_it:
        cand = score(out_dir)
        has_active = os.path.isfile(os.path.join(active, "model.onnx"))
        if has_active:
            better, reason, nums = compare(score(active), cand, cfg["registry"])
        else:
            reason = critical_check(cand, cfg["registry"])
            better, reason, nums = not reason, reason or "no active model yet", {}
        report["decision"] = {"would_promote": better, "reason": reason, **nums}
        return report
    report["decision"] = promote(cfg, score)
    return report


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True)
    ap.add_argument("--zip")
    ap.add_argument("--base-url")
    ap.add_argument("--site")
    ap.add_argument("--token-env", default="SHAWAF_TOKEN")
    ap.add_argument("--skip-ingest", action="store_true")
    ap.add_argument("--promote", action="store_true", help="swap in the candidate if it passes the gate; without it nothing live changes")
    ap.add_argument("--resume", action="store_true", help="continue a training run that was stopped part-way")
    a = ap.parse_args()
    cfg = load_config(a.config)

    from shawaf_train import export, feedback, prepare, train
    from shawaf_train.evaluate import evaluate

    def ingest() -> Dict:
        if a.zip:
            with open(a.zip, "rb") as f:
                blob = f.read()
        else:
            if not (a.base_url and a.site):
                raise SystemExit("give --zip, or --base-url and --site, or --skip-ingest")
            fb = cfg["feedback"]
            blob = feedback.fetch(a.base_url, a.site, os.environ[a.token_env], fb["uncertain_below"], fb["export_limit"])
        return feedback.ingest(cfg, blob, feedback.model_detector(cfg))

    steps: Dict[str, Optional[Callable]] = {
        "ingest": None if a.skip_ingest else ingest,
        "prepare": lambda: prepare.prepare(cfg)["images"],
        "train": lambda warm: train.train(cfg, resume=a.resume, warm_start=warm),
        "export": lambda ck: export.export(cfg, ck),
        "evaluate": lambda d: evaluate(cfg, d, write=d == cfg["export"]["out_dir"]),
    }
    print(json.dumps(cycle(cfg, steps, a.promote), indent=2))


if __name__ == "__main__":
    main()
