# ppe-rfdetr-small (optional helmet and vest model)

- Source: https://huggingface.co/infra-intelligence/ppe-rfdetr-small
- Weights and code: Apache License 2.0, Copyright 2026 Infra Intelligence. Fine-tuned from RF-DETR Small (Roboflow, Apache-2.0). The head classifier holds unmodified DINOv2-small weights (Apache-2.0).
- Not stored in this repository. `python3 scripts/fetch_models.py` downloads the two ONNX files and checks their SHA-256.
- `ai-workers/worker/extra_models.py` re-implements the authors' published post-processing (head merge, fallback head box, person/head/vest assignment) in plain numpy.
- The authors' own numbers: helmet-off found 85.7% of the time on their test set (their target was 90%), mostly hats and hoods taken for helmets. Their card says it is not for enforcement.
- The authors' training data mixes CC BY and CC BY-SA images (see NOTICE and ATTRIBUTION.csv in the model repository). Check that is acceptable for your use before relying on the weights in a commercial setting.
