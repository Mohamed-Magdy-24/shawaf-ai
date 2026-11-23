# Real model frame verification, 2026-11-23

Model: data/models/yolox_nano_fp32.onnx
SHA256: c789161ed43c8269fcd4e67c67eeeb4e80c622da2eb296a20bc6007bd18a0b7d
Actual ONNX Runtime CPU input/output: [1,3,416,416] / [1,3549,85].
This is the bundled 80-class COCO YOLOX detector, not a PPE detector.
Known model preprocessing is raw BGR float32 pixels, without /255 scaling.
Model selection uses its exact checksum and tensor signature, not its filename.

Test image source:
https://raw.githubusercontent.com/ultralytics/ultralytics/main/ultralytics/assets/bus.jpg

Actual detections: bus 0.877, person 0.869, person 0.780, person 0.773.
The previous normalized input produced zero detections at the default threshold.

Ran CameraPipeline.process_frame on the real image, with the real model,
whole-frame polygon, actual gRPC client and local Go edged server connected
to real PostgreSQL. One restricted_zone.entry.detected event and NEW violation
were persisted with a nonempty annotated JPEG; no PPE event was emitted.
The snapshot was visually inspected: it shows three correctly bounded people.
Shadow mode was left at its default true, so subject_status is
ADVISORY_PENDING_REVIEW, not biometric identification. Event severity is CRITICAL.

30 Python worker tests pass, including model signature, BGR pixel preservation,
environment model path and explicit model-path override regressions.

This does NOT certify Windows/Docker startup, RTSP connectivity or decoding of
the user's camera, enrolled-person recognition, or an end-to-end UI journey
for this newly generated event. The real model is mounted by Compose from
../data/models to /app/models; its presence inside a running container was
not inspected here. Restarting the worker requires rebuilding its image.
