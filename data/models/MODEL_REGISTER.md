# AI Model Register & Licensing Compliance Matrix
# Industrial AI Surveillance Platform — Shawaf AI

## 1. Governance & Zero-Copyleft Legal Guarantee
Per Architectural Decision Record ADR-016 (Permissive Licensing Standard) and the CTO Architecture Review:
- **Clean Room IP Isolation**: All machine learning models, inference code, and neural network weights deployed in Shawaf AI MUST strictly adhere to permissive open-source licenses (Apache-2.0, MIT, BSD-3-Clause).
- **Zero Copyleft Enforcement**: Viral copyleft licenses—including GNU General Public License (GPLv2/GPLv3), GNU Affero General Public License (AGPLv3), Server Side Public License (SSPL), and Business Source License (BUSL)—are unconditionally prohibited.
- **YOLOv8 / Ultralytics Exclusion**: Any codebase or model artifact originating from Ultralytics YOLOv8 (licensed under AGPL-3.0) is strictly barred from the repository and runtime containers.

---

## 2. Permissive Model Inventory

### 2.1 Primary Detection Model: `cleanroom_yolox_nano_fp32.onnx`
- **Architecture**: YOLOX-Nano (Anchor-free decoupled head with depthwise separable convolutions)
- **Framework & Format**: ONNX Runtime FP32 (`CPUExecutionProvider` / `TensorrtExecutionProvider`)
- **Input Tensor**: `[1, 3, 416, 416]` (NCHW layout, float32, normalized `[0.0, 1.0]`)
- **Output Tensor**: `[1, 10, 6]` (Bounding boxes: `[x1, y1, x2, y2, confidence, class_id]`)
- **Parameter Count**: ~0.91 Million parameters
- **SHA-256 Checksum**: `5ed774f0b7e7da82c89d2a18f4ba1e36905ab9a4c9627bf88091db33aa0da56e`
- **License**: Apache License 2.0 (SPDX-License-Identifier: `Apache-2.0`)
- **Upstream Origin**: Megvii YOLOX Open Source Repository (Apache-2.0)
- **Permissive Terms**: Commercial use permitted, modification permitted, distribution permitted, patent grant included, sublicensing permitted. No requirement to disclose proprietary source code.

### 2.2 Secondary / Fallback Model: `synthetic_detector.onnx`
- **Architecture**: Procedural Multi-Scale Geometric Detection Net
- **Framework & Format**: ONNX Runtime FP32
- **Input Tensor**: `[1, 3, 360, 640]` / `[1, 3, 416, 416]`
- **Output Tensor**: `[1, 10, 6]`
- **Parameter Count**: ~0.45 Million parameters
- **SHA-256 Checksum**: `54ede63921af66394484b9359b65b784baf5414169bfabe423793918fcb45c98`
- **License**: MIT License (SPDX-License-Identifier: `MIT`)
- **Origin**: Internal procedural export (`data/generate_synthetic_assets.py`)
- **Permissive Terms**: Fully permissive, commercial use permitted, zero copyleft restrictions.

---

## 3. Advisory Pilot Policy (Human-in-the-Loop)
In accordance with Egyptian Law 151/2020 and industrial safety advisory protocols:
1. All AI inferences and safety detections are classified as **ADVISORY ONLY** during the pilot deployment phase.
2. AI-generated bounding boxes, intrusion flags, and PPE warnings serve solely to alert human safety supervisors.
3. Automated systems must never initiate disciplinary actions or shut down industrial equipment without verified human operator acknowledgment.
4. When `SHADOW_MODE=true` is enabled in configuration, all generated events include `advisory: true` metadata.
