# Many-camera stress test (software side)

Tools: `backend/cmd/loadsim` (heartbeats, events, API readers, WebSocket clients) and `scripts/loadsim_seed.sh N`
(creates site SIMLOAD with N cameras). Needs `LOADSIM_USER`, `LOADSIM_PASS`, `LOADSIM_EDGE_TOKEN`.

## What was measured (and what was not)
Sandbox: 1 vCPU and 2 GB RAM shared by Postgres, edged and the load generator. These are NOT numbers for the
Windows PC. They give the software-side ceiling and a per-camera cost. No real video or AI inference was run
at this scale (the worker is separate, see below).

| Load | Result |
|---|---|
| 400 cameras, heartbeat every 5 s, 6 events/camera/min (40 events/s) | 0 errors. edged ~14-17% of one core, ~30 MB RSS. Ingest p50 4-20 ms, p95 10-200 ms |
| 60 events/camera/min (400 events/s offered) | ingest p50 230-420 ms |
| 120-180 events/camera/min (~1200 events/s offered) | saturates at ~400-470 events/s, p95 ~2 s |

Bottleneck of the software: one database transaction per event plus WebSocket fan-out, on one shared core.
`synchronous_commit=off` made no difference, so disk sync is not the limit.

Fixed during the test (each has a test): `handleGetSiteCameras` N+1 (284 ms -> 50 ms at 400 cameras),
and WebSocket broadcast no longer blocks event ingest (ingest p95 1779 -> 1105 ms with 4 clients at 400 ev/s).

## Camera count
A real camera raises far fewer than 6 events/min, so event ingest and the API are not the limit: the measured
~400 events/s corresponds to several thousand cameras on the software side. The real limit is AI inference in the worker.
Measured with `capacity_probe.py` on this CPU: 1-4 cameras held 3 fps at 1280x720 (p95 67-113 ms per frame).

Per-camera cost estimate:
- edged + DB: about 0.03-0.04% of one core and ~75 KB RAM per camera at 6 events/min (extrapolated from 400 cameras).
- Worker on CPU: about one core per 1-3 cameras at 3 fps (this is the number that decides the camera count).
- Live sessions are capped by named constants (32 total, 4 per user, 8 per camera).

## Scaling
- CPU: worker inference scales about linearly with cores until memory bandwidth limits it. edged/DB scale until the per-event transaction path, then need a faster disk or batching.
- RAM: edged is tens of MB. Each worker needs its model plus frame buffers, so budget a few hundred MB per worker process.
- GPU: moves inference from ~1-3 cameras per core to dozens of cameras per GPU (use `deploy/docker-compose.gpu.yml`). NOT measured here.

## Only his PC can prove
The real camera count on his hardware. Run `ai-workers/bench/capacity_probe.py` there and keep the default capacity at 1 until it is measured.
