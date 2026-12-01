# Alarm feedback and model retraining

The system gets better from the operators' own verdicts. Nothing retrains or swaps a model by itself without a check.

## 1. What operators do
Open an alarm and press **Correct alarm** or **Wrong alarm**. An alarm dismissed as a false positive counts as wrong. An acknowledged or resolved alarm without a verdict counts as nothing. The verdict can be changed.
The Analytics page shows, per alarm type, how many alarms were judged and what share was correct.

## 2. What is stored
Since version 0.9.0 the worker keeps an unmarked copy of the frame next to each evidence snapshot (`<name>.clean.jpg`). The snapshot itself has marks drawn on it and cannot be used to train. It is deleted together with the alarm (retention, clean-up, delete). Alarms from before 0.9.0 have no clean frame and are left out of exports. Frames stay on the factory server.

## 3. The retraining loop (run on a machine with a Python training environment)
Install `training/requirements.txt` and download the data once (`python -m shawaf_train.fetch_data`). Set `DATA_ROOT` (datasets and your own footage), `WORK_DIR` (scratch space) and `MODELS_DIR` (the folder the worker reads, normally `data/models`).

| Part | Command | What it does |
| --- | --- | --- |
| 1. Get feedback | `python -m shawaf_train.feedback --config configs/factory_v1.yaml --base-url URL --site SITE_ID` (token in `SHAWAF_TOKEN`, administrator only) | Downloads the verdicts and clean frames. Wrong alarms become hard examples. Correct and unsure alarms go to `to_label` to have their boxes checked by a person (CVAT or Label Studio, see `footage.py`). |
| 2. Prepare | `python -m shawaf_train.prepare --config configs/factory_v1.yaml` | Merges all sources. The test split never changes and never receives feedback images. |
| 3. Train | `python -m shawaf_train.train --config configs/factory_v1.yaml` | First model: from COCO weights. |
| 4. Export and score | `python -m shawaf_train.export ...` then `python -m shawaf_train.evaluate ...` | ONNX plus a per-class report (AP50, precision, recall, speed). |
| 5. Compare and swap | `python -m shawaf_train.registry promote --config ...` | Scores the new and the live model on the same test split. It swaps only if no compared class loses more than `max_class_drop`, the mean AP50 gain reaches `min_mean_gain` and speed stays within `max_speed_ratio` (all in the yaml). The old model is archived. |
| 6. Roll back | `python -m shawaf_train.registry rollback --config ...` | Puts the previous model back. Run it twice to undo the rollback. |

Parts 1 to 5 in one command, safe to put in cron: `python -m shawaf_train.retrain --config configs/factory_v1.yaml --base-url URL --site SITE_ID`. Add `--dry-run` to see the decision without swapping. After a swap, restart the worker so it loads the new model.
`python -m shawaf_train.registry status` shows the live model and the archived ones.

## 4. Adding your own labelled footage
Cut frames with `python -m shawaf_train.footage ... --prelabel`, fix the boxes in CVAT, export in YOLO format and put them under `$DATA_ROOT/own_footage/{train,val,test}`. This is the way to teach classes that have no public data (hair net, face mask, cartons, other items). Add the class name to `classes` in the yaml first.

## 5. What this does not promise
- A better score on the fixed test set is not the same as fewer false alarms in the factory. Check the Analytics verdict share over time.
- Few test boxes make a score noisy. A class below `min_test_boxes` cannot decide a swap.
- Nothing here reaches 100 percent. Keep the test set honest and add real footage.
