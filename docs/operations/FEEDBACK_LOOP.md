# Alarm feedback and model retraining

The system gets better from the operators' own verdicts. Nothing swaps the live model without a person running the promote command, and no verdict becomes a label without a person checking the boxes.

## 1. What operators do
Open an alarm and press **Correct alarm** or **Wrong alarm**. An alarm dismissed as a false positive counts as wrong. An acknowledged or resolved alarm without a verdict counts as nothing. The verdict can be changed.
The Analytics page shows, per alarm type, how many alarms were judged and what share was correct.

## 2. What is stored
Since version 0.9.0 the worker keeps an unmarked copy of the frame next to each evidence snapshot (`<name>.clean.jpg`). The snapshot itself has marks drawn on it and cannot be used to train. It is deleted together with the alarm (retention, clean-up, delete). Alarms from before 0.9.0 have no clean frame and are left out of exports. Frames stay on the factory server.

## 3. The retraining loop (run on a machine with a Python training environment)
Install `training/requirements.txt` and download the data once (`python -m shawaf_train.fetch_data`). Set `DATA_ROOT` (datasets and your own footage), `WORK_DIR` (scratch space) and `MODELS_DIR` (the folder the worker reads, normally `data/models`).

| Part | Command | What it does |
| --- | --- | --- |
| 1. Get feedback | `python -m shawaf_train.feedback --config configs/factory_v1.yaml --base-url URL --site SITE_ID` (token in `SHAWAF_TOKEN`, administrator only) | Downloads the verdicts and clean frames. Every frame (wrong, correct, unsure) goes to `to_label` with the model's boxes as a starting point and its verdict in `verdicts.json`. A verdict does not say where the boxes are, so nothing is labelled automatically. |
| 1b. Check the boxes | Fix the boxes in CVAT or Label Studio (see `footage.py`), then `python -m shawaf_train.feedback --config ... --approve fb_ID ...` | Moves the checked frames into `reviewed`, the only feedback folder training reads. A reviewed frame with no boxes is a confirmed negative. |
| 2. Prepare | `python -m shawaf_train.prepare --config configs/factory_v1.yaml` | Merges all sources. The test split never changes and never receives feedback images. |
| 3. Train | `python -m shawaf_train.train --config configs/factory_v1.yaml` | First model: from COCO weights. |
| 4. Export and score | `python -m shawaf_train.export ...` then `python -m shawaf_train.evaluate ...` | ONNX plus a per-class report (AP50, precision, recall, speed). |
| 5. Compare and swap | `python -m shawaf_train.registry promote --config ...` | Scores the new and the live model on the same test split. It swaps only if no compared class loses more than `max_class_drop`, the mean AP50 gain reaches `min_mean_gain`, speed stays within `max_speed_ratio`, and every critical class passes on the site holdout (below). All limits are in the yaml. The old model is archived. |
| 6. Roll back | `python -m shawaf_train.registry rollback --config ...` | Puts the previous model back. Run it twice to undo the rollback. |

Parts 2 to 4 in one command: `python -m shawaf_train.retrain --config configs/factory_v1.yaml --base-url URL --site SITE_ID`. By default it only trains a candidate, scores it and reports whether it would be promoted. The live model does not change. Add `--promote` yourself, after reading the report, to swap. Do not schedule `--promote`. After a swap, restart the worker so it loads the new model.
`python -m shawaf_train.registry status` shows the live model and the archived ones.

### Critical classes and the site holdout
`registry.critical_classes` (person, fire, smoke by default) are checked on `evaluate.holdout_dir`: YOLO `images/` and `labels/` from a site the model never trains on. A critical class needs at least `critical_min_boxes` holdout boxes, a recall of at least its floor (`critical_min_recall`, or the per-class value in `critical_min_recall_by_class`, 0.88 for person) and no more than `critical_max_false_alarms_per_image` (0.2).

**Operating confidence.** The holdout is scored at every confidence in `evaluate.holdout_conf_sweep`. The lowest one where every critical class meets its floor and limit becomes the model's operating confidence (saved in `model.json`; the worker uses it unless `FACTORY_CONF` is set). A candidate must also have recall at least as high and false alarms at most as high as the live model at that same confidence. If no confidence meets both limits, the swap is blocked. The limits are never relaxed to fit. Too few boxes, or no holdout folder, blocks the swap. Every holdout frame is also compared (difference hash) with the train, val and test frames: if any match, the swap is blocked until they are removed. Keep the holdout from a different site and different days than your training footage. The class is not skipped. Until you add holdout footage that includes fire and smoke, a swap is blocked on purpose.

### What the ingest refuses
Frames with an id that is not a plain name, an unknown verdict, a missing image, an image over `feedback.max_image_bytes` (10 MB) or an unreadable image are counted and skipped. A frame that is already in `to_label` or `reviewed` is never overwritten, so boxes a person fixed are safe. Boxes are clamped to the frame.

## 4. Adding your own labelled footage
Cut frames with `python -m shawaf_train.footage ... --prelabel`, fix the boxes in CVAT, export in YOLO format and put them under `$DATA_ROOT/own_footage/{train,val,test}`. This is the way to teach classes that have no public data (hair net, face mask, cartons, other items). Add the class name to `classes` in the yaml first.

## 5. What this does not promise
- A better score on the fixed test set is not the same as fewer false alarms in the factory. Check the Analytics verdict share over time.
- Few test boxes make a score noisy. A class below `min_test_boxes` cannot decide a swap.
- Nothing here reaches 100 percent. Keep the test set honest and add real footage.
