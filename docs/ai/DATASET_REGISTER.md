# Training dataset register

Rule: only data with a licence that allows internal and commercial use. No scraped images, no private images.
Every source below was read at its own page; the licence line is what that page states. A mirror that states a
different licence than the original is recorded as a conflict and the stricter reading is followed (attribution kept).

The pipeline reads these through `training/configs/factory_v1.yaml`. A source whose folder is absent is skipped and shown as "missing" in `manifest.json`.

## In use

| Source | What it gives | Size | Licence | Where | Integrity |
|---|---|---|---|---|---|
| PPE detection, Roboflow export by VincentGOURBIN | helmet, no-helmet, vest, no-vest, person | 3,712 images | CC BY 4.0 (stated in README.roboflow.txt) | https://huggingface.co/datasets/VincentGOURBIN/ppe-detection (Roboflow project vincentspace/ppe-detection-1-cniwr, v2) | HF revision 32d08a6ff3b3e66c96eef360ee847dc35f7177ae |
| Hard Hat Detection (Voxel51 copy of the Kaggle set) | helmet, bare head, person | 5,000 images | CC0 1.0 | https://huggingface.co/datasets/Voxel51/hard-hat-detection | HF revision d11e7d6b69ba1a22422db3230c0415d39a699d7c |
| CigDet, Mendeley Data | cigarette | 446 train, 111 test | CC BY 4.0, DOI 10.17632/6hyrr8typ7.1 | https://data.mendeley.com/datasets/6hyrr8typ7/1 | zip SHA-256 ef2ab181b62e93198654a333ae82b80bf3e08eafcc53e3c865340665936bae41 |
| D-Fire, Venancio, Lisboa and Barbosa | smoke, fire | 21,527 images | CC0 1.0 in the original repo LICENSE; one mirror says CC BY 4.0, so the citation is kept | https://github.com/gaia-solutions-on-demand/DFireDataset, frozen copy https://huggingface.co/datasets/Stevebirth/fire-ulm-dfire | zip SHA-256 a128a072a0b17dc538c4c6660053fa37a5c29bbf6aef1c3b93885127adf51663 |

Attribution to keep: D-Fire: "An automatic fire detection system based on deep convolutional neural networks for low-power, resource-constrained devices", Venancio, Lisboa, Barbosa. CigDet: Mendeley Data, DOI above. PPE detection: Roboflow Universe project vincentspace/ppe-detection-1-cniwr.

Caveat for all four: the licence covers the collection. The pictures inside come from the web, and these pages disclaim ownership of each picture. The trained weights are an internal tool, not a redistribution of the pictures.

Exact duplicate pictures across sources are dropped before splitting (`prepare.py`), so one picture cannot sit in both train and test. Near duplicates (the same scene cropped or resized) are not detected.

## Needs a manual download (switches on when the folder exists)

| Source | What it gives | Licence | Why it is manual |
|---|---|---|---|
| PPE dataset in an industrial cheese production environment (IEEE DataPort) | hair nets, face masks, gloves, real plant images | Creative Commons Attribution | free IEEE login required. https://ieee-dataport.org/documents/personal-protective-equipment-dataset-industrial-cheese-production-environment-hairnets |
| Humans in the Loop medical mask dataset | face with mask, without mask, incorrect mask | CC0 | download is behind a form. https://humansintheloop.org/resources/datasets/medical-mask-dataset/ |
| The factory's own footage | everything, in the real light and angles | own | `shawaf_train.footage` cuts frames, label them in CVAT or Label Studio |

After downloading, put the folder under DATA_ROOT, fill its `class_map` in the config from the class names in its `dataset.yaml`, and run the pipeline again.

## Looked at and not used

| Source | Reason |
|---|---|
| Ultralytics Construction-PPE | AGPL-3.0, not permissive |
| Roboflow Universe sets | not downloadable without an account here, licences vary per set |
| Kaggle sets | login needed |
| Mask sets on Hugging Face (HuangYiYang, sumitpardhiya, poolrf2001) | classification only or unclear origin |

## No permissive source found (not trained)

Lit versus unlit cigarette, a knife or box cutter in a hand, blood or injury, fights. A fight or a fall needs a clip or body-pose method, not a single-picture detector; see MODEL_REGISTER.md for what is and is not built.

Code used for training: YOLOX (Megvii, Apache-2.0) with its COCO "nano" start weights (Apache-2.0).
