> **Not the canonical copy:** The model register of record is [`data/models/MODEL_REGISTER.md`](../../data/models/MODEL_REGISTER.md), which sits with the artifacts and covers every model file in the repository — including the Re-ID model (`reid/osnet_x0_25_msmt17.onnx`), which this copy omits. This copy is retained for its section 2.4 face-model notes (weights not in git); do not treat it as the register of record.
>
> **Checksum discrepancy — owner confirmation needed:** For the cleanroom model (`cleanroom_yolox_nano_fp32.onnx`), both copies of this register state SHA-256 `5ed774f0b7e7da82c89d2a18f4ba1e36905ab9a4c9627bf88091db33aa0da56e`, but the first "Verified File Hashes" list in `data/SOURCES.md` states `1df40740555470ffafc2ef369f3b4c83c6b2b1992140b0928d4905aabc3b3b0f` for the same file. Which value is correct has not been verified here and needs owner confirmation; neither value was changed by this note.

# AI Model Register & Licensing Compliance Matrix
# Industrial AI Surveillance Platform — Shawaf AI

## 1. Governance & Zero-Copyleft Legal Guarantee
Per Architectural Decision Record ADR-016 (Permissive Licensing Standard) and the CTO Architecture Review:
- **Clean Room IP Isolation**: All machine learning models, inference code, and neural network weights deployed in Shawaf AI MUST strictly adhere to permissive open-source licenses (Apache-2.0, MIT, BSD-3-Clause).
- **Zero Copyleft Enforcement**: Viral copyleft licenses—including GNU General Public License (GPLv2/GPLv3), GNU Affero General Public License (AGPLv3), Server Side Public License (SSPL), and Business Source License (BUSL)—are unconditionally prohibited.
- **YOLOv8 / Ultralytics Exclusion**: Any codebase or model artifact originating from Ultralytics YOLOv8 (licensed under AGPL-3.0) is strictly barred from the repository and runtime containers.
- **Face matching is optional and off by default** (see section 2.4 of `docs/ai/MODEL_REGISTER.md` for the exact models):
  - Detection of people, helmets and vests produces impersonal bounding boxes only.
  - An administrator can switch on face matching. It uses the two permissively licensed models listed in section 2.4, whose weights are not in git. A match is only a lead for a person to check, never an automatic identification.
  - Enrolment photos are stored encrypted and are admin-only. InsightFace, ArcFace, AdaFace, CosFace and any non-commercial or copyleft face weights remain excluded.
  - Whether this satisfies Egyptian Personal Data Protection Law 151/2020 has not been reviewed by a lawyer.

---

## 2. Permissive Model Inventory

### 2.1 Primary Detection Model: `yolox_nano_fp32.onnx`
- **Architecture**: YOLOX-Nano (Anchor-free decoupled detection head with depthwise separable convolutions)
- **Framework & Format**: ONNX Runtime FP32 (`CPUExecutionProvider` baseline, optional `CUDAExecutionProvider` / `TensorrtExecutionProvider` per ADR-016)
- **Input Tensor**: `[1, 3, 416, 416]` (NCHW layout, float32, normalized `[0.0, 1.0]`)
- **Output Tensor**: `[1, 3549, 85]` (Anchor-free decoupled grids: `[cx, cy, w, h, obj_conf, class_probs...]`)
- **Parameter Count**: 904,495 (~0.904M parameters, 369 ONNX graph nodes)
- **File Size**: 3,659,407 bytes (~3.66 MB)
- **Precision**: FP32 (Full Precision IEEE 754)
- **SHA-256 Checksum**: `c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d`
- **Hardware Profile**: CPU baseline (~7.5 ms mean latency on 8-core host, 68 MB base RSS)
- **Upstream Source Code**: Megvii-BaseDetection/YOLOX (GitHub repository)
- **Upstream Model Release**: `https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx`
- **Code License**: Apache License 2.0 (SPDX-License-Identifier: `Apache-2.0`)
- **Weights License**: Apache License 2.0 (SPDX-License-Identifier: `Apache-2.0`)
- **Permissive Terms**: Commercial use permitted, modification permitted, distribution permitted, patent grant included, sublicensing permitted. Zero copyleft / zero disclosure requirement for proprietary code.

### 2.2 Secondary Cleanroom Model: `cleanroom_yolox_nano_fp32.onnx`
- **Architecture**: Procedural Conv + GlobalAveragePool + Gemm Head
- **Framework & Format**: ONNX Runtime FP32
- **Input Tensor**: `[1, 3, 416, 416]` (NCHW, float32)
- **Output Tensor**: `[1, 10, 6]` (Pre-decoded bounding boxes: `[x1, y1, x2, y2, score, class_id]`)
- **Parameter Count**: 1,468 parameters (6 ONNX graph nodes)
- **File Size**: 6,393 bytes
- **SHA-256 Checksum**: `5ed774f0b7e7da82c89d2a18f4ba1e36905ab9a4c9627bf88091db33aa0da56e`
- **Origin**: Internal procedural export (`data/generate_synthetic_assets.py`)
- **License**: Apache-2.0 (Internal Cleanroom)

### 2.3 Fallback Test Model: `synthetic_detector.onnx`
- **Architecture**: Procedural Multi-Scale Geometric Detection Net
- **Framework & Format**: ONNX Runtime FP32
- **Input Tensor**: `[1, 3, 360, 640]` / `[1, 3, 416, 416]`
- **Output Tensor**: `[1, 10, 6]`
- **File Size**: 3,527 bytes
- **SHA-256 Checksum**: `54ede63921af66394484b9359b65b784baf5414169bfabe423793918fcb45c98`
- **License**: MIT License (SPDX-License-Identifier: `MIT`)
- **Origin**: Internal procedural cleanroom export (`data/generate_synthetic_assets.py`)
- **Permissive Terms**: Fully permissive, commercial use permitted, zero copyleft restrictions.

---


## 2.4 Face models (optional, off by default, verified 25 Nov 2026)

These two files are not in git. They are used only when an admin turns on Face matching. The detection and landmark weights of InsightFace (non-commercial) are NOT used.

| Role | Model | Licence (read from the source) | Source | sha256 |
| --- | --- | --- | --- | --- |
| Face detector with 5 landmarks | YuNet `face_detection_yunet_2023mar.onnx` | MIT, "Copyright (c) 2020 Shiqi Yu" | https://raw.githubusercontent.com/opencv/opencv_zoo/main/models/face_detection_yunet/LICENSE ; model from https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet | `8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4` |
| Face embedding (512-d) | AuraFace v1, recognition graph only, ONNX export `imagent/auraface-onnx` of `fal/AuraFace-v1` commit af6d057c9b0ec4071d4c49c80e3539258798b609 | Apache-2.0 (front matter of https://huggingface.co/fal/AuraFace-v1/raw/main/README.md; "trained on commercially and publicly available data") | https://huggingface.co/imagent/auraface-onnx | `d2c9d76203c75749d9fee70353eb7698894f751cd9b6f562752596c553222c01` |

Not verified: the training-data licences themselves beyond the model card's statement, and Egyptian Personal Data Protection Law 151/2020 compliance (needs a lawyer). Enrolment photos are stored as AES-GCM ciphertext, admin-only.

---

### 2.5 Factory violation detector: `factory/model.onnx` (trained in this repository)

- Architecture and code: YOLOX-nano (Megvii, Apache-2.0), fine-tuned from the COCO nano weights (Apache-2.0) by `training/` (pipeline, configs and the Arabic GPU runbook are in the repository). No Ultralytics code is used.
- Training data: the sources in `docs/ai/DATASET_REGISTER.md` only (PPE detection CC BY 4.0, Hard Hat CC0, CigDet CC BY 4.0, D-Fire CC0). Attribution is kept in that register. No scraped or private images.
- This file: 4 epochs at 416 px on a 1-core CPU, at most 1,500 images per source (4,151 training images). It is a CPU-sized model, not the best this data can give: `training/RUNBOOK_AR.md` runs the full config on a GPU.
- Measured on held-out images of the same public sources (625 images, score >= 0.25, IoU >= 0.5). These are not the factory's cameras. Expect lower numbers there until the factory's own frames are labelled.

| class | train boxes | test boxes | AP50 | precision | recall | status |
|---|---:|---:|---:|---:|---:|---|
| person | 3355 | 95 | 0.818 | 0.699 | 0.832 | good |
| helmet | 7061 | 596 | 0.838 | 0.789 | 0.815 | good |
| no_helmet | 1924 | 144 | 0.756 | 0.604 | 0.806 | good |
| head_cover | 0 | 0 | - | - | - | not_trained |
| no_head_cover | 0 | 0 | - | - | - | not_trained |
| face_mask | 0 | 0 | - | - | - | not_trained |
| no_face_mask | 0 | 0 | - | - | - | not_trained |
| vest | 1388 | 29 | 0.768 | 0.634 | 0.897 | not_enough_test_data |
| no_vest | 1124 | 30 | 0.719 | 0.526 | 0.667 | good |
| cigarette | 446 | 111 | 0.684 | 0.619 | 0.703 | good |
| smoke | 1091 | 309 | 0.521 | 0.650 | 0.498 | weak |
| fire | 1373 | 382 | 0.462 | 0.481 | 0.510 | weak |

- Status rule (`training/configs/factory_v1.yaml`, `evaluate`): good = AP50 >= 0.60, recall >= 0.60, precision >= 0.50 with at least 30 test boxes; weak = trained but below that; not_trained = no training data; not_enough_test_data = fewer than 30 test boxes. The worker only offers a rule when its classes are good or weak.
- CPU speed, 1 thread: median 24.6 ms per sample (resize, network, NMS), p95 25.6 ms. The worker samples it at the PPE rate (0.5 per second by default), so it adds roughly 1% of one core per camera.
- Not trained, no rule offered: hair net (head_cover), face mask (face_mask). Data needs a manual download (see the dataset register) or the factory's own labelled frames.
- Not built at all: lit versus unlit cigarette, knife or box cutter in a hand, blood or injury, fights by pose or video, falls by pose. No licensed data was found for the first three. Fights and falls keep the existing geometry heuristics (`fight`, `fall` rules), which were never measured on real footage.
- Held-out images may share scenes with training images (same collection, exact duplicates removed, near duplicates not). The numbers are therefore optimistic.

## 3. Verbatim Quoted License Texts (Code & Weights)

### 3.1 Upstream Code License (Megvii YOLOX — Apache License 2.0)
```
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.
      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work.

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to use, reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and
      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and
      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work; and
      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied.

   8. Limitation of Liability. In no event and under no legal theory
      shall any Contributor be liable to You for damages, including any
      direct, indirect, special, incidental, or consequential damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License.
```

### 3.2 Pre-Trained Weights License (Megvii YOLOX Pre-Trained Weights — Apache License 2.0)
```
The Megvii YOLOX model weights released under:
https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_nano.onnx
are distributed under the Apache License, Version 2.0.

Copyright 2021 Megvii, BaseDetection Authors.
Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```

---

## 4. Verification Checksum Audit
| Model Artifact | Relative Path | SHA-256 Checksum | License | Verification Status |
|---|---|---|---|---|
| Primary Detection (Real YOLOX-Nano) | `data/models/yolox_nano_fp32.onnx` | `c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d` | Apache-2.0 | VERIFIED_MEASURED |
| Secondary Cleanroom Test Net | `data/models/cleanroom_yolox_nano_fp32.onnx` | `5ed774f0b7e7da82c89d2a18f4ba1e36905ab9a4c9627bf88091db33aa0da56e` | Apache-2.0 | VERIFIED_CLEANROOM |
| Procedural Synthetic Fallback | `data/models/synthetic_detector.onnx` | `54ede63921af66394484b9359b65b784baf5414169bfabe423793918fcb45c98` | MIT | VERIFIED_SYNTHETIC |
| Factory violation detector (YOLOX-nano fine-tune) | `data/models/factory/model.onnx` | `a1c8d7dc5d86273475db535722bd461178f36406d405624d568947559afcd29d` | Apache-2.0 code and start weights; training data per docs/ai/DATASET_REGISTER.md | VERIFIED_MEASURED (held-out public data only) |
