# Scale: how many cameras, and how to measure it

Default stays at 1 camera (`WORKER_MAX_PIPELINES=1`). Raise it only after measuring on your PC.

## Measure (one command)
```powershell
docker compose -f deploy\docker-compose.local.yml exec ai-worker python bench/capacity_probe.py --model /app/models/yolox_nano_fp32.onnx --fps 5 --seconds 8 --max 16
```
It runs 1, 2, 3 ... cameras at once (video decode plus detection at the frame rate you need) and stops when a
camera falls behind. It prints how many cameras this PC really holds, whether the CPU or GPU was used, and the
number to put in `WORKER_MAX_PIPELINES` in `.env` (25% headroom). Then `docker compose up -d ai-worker`.

## GPU
`deploy/docker-compose.gpu.yml` builds the worker from `ai-workers/Dockerfile.gpu` (CUDA 12, onnxruntime-gpu).
Without a usable GPU the same code runs on the CPU. Run the probe again after switching: the first line says
`CUDAExecutionProvider` when the GPU is used.

## Limits and backpressure already in the code
- Worker memory and CPU per container: `WORKER_MEM_LIMIT` (default 1536m) and `WORKER_CPUS` (default 2.0) in `.env`.
  Raise both when you raise the camera count (about 1 GB and 1 CPU per camera is the planning figure until measured).
- Each camera keeps only the newest frame (bounded queue, older frames are dropped), so a slow model never builds a backlog.
- Live video: at most 32 sessions in total, 4 per user, 8 per camera.
- Database connections: `EDGED_DB_MAX_OPEN_CONNS` (default 25, range 2 to 200).

## Camera stability settings (all optional, defaults shown)
- `WORKER_MAX_PIPELINES` (1): cameras analysed at once. A second camera is refused while this is 1. Set 2 or `auto`.
- `RTSP_GUARD_DISCONNECT_GRACE_SECONDS` (25, range 1 to 300): how long the camera connection guard keeps a camera's slot after the last viewer or worker disconnects, so a quick reconnect does not open a new camera session.
- `DECODER_STALL_SEC` (10): a camera that sends no frame for this long is treated as stalled and reconnected.
- `DECODER_FIRST_FRAME_TIMEOUT_SEC` (20): the same, while waiting for the first frame after a connect.
- `DECODER_RECONNECT_MIN_SEC` (1) and `DECODER_RECONNECT_MAX_SEC` (30): retry delay grows between these and resets only after a real frame arrives.
- `SHAWAF_INTRUSION_MIN_GAP_SEC` (10, capped by the zone cooldown): minimum gap between two intrusion alerts in one zone. A person held back by the gap still alerts later if they are still inside.
- If a camera keeps failing, the backend asks the worker for a fresh relay lease about every 30 to 45 seconds.

## What was measured in the build sandbox (1 CPU, not your PC)
- Probe at 3 fps, 1280x720, CPU: 1 to 4 cameras all held 3.0 fps (p95 67 to 113 ms). Numbers on your PC will differ. This only proves the tool works.
- Database: 600,000 violations for one site. Latest-50 list 0.04 ms (index). 14-day daily counts 180 ms, status count 50 ms.
  A test index on (site, status) was tried and the planner did not use it, so none was added. Existing indexes are adequate at this size.
- NOT measured: real cameras, GPU, many sites at once, sustained load for days.
