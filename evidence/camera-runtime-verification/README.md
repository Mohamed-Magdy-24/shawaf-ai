# Camera registration / real worker verification, 2026-11-23

No factory secrets are included. RTSP server credentials and service token were
randomly generated at runtime. The controlled server was real RTSP, publishing
the public bus/person image already sourced in evidence/worker-real-frame/.
No successful real-factory LAN test is claimed by this evidence.

Actual runtime integration:
1. A running RTSP server required authentication and published H264 over TCP.
2. POST test-connection performed DNS, TCP, RTSP authentication and DESCRIBE,
   then spawned real ffmpeg and decoded its PNG output. Actual dimensions and
   codec, measured timings, and null/unmeasured FPS appear in probe.json.
3. POST camera registration persisted a real row in PostgreSQL, then the private
   worker API accepted a pipeline without restarting the worker. Model had to
   be loaded and site had to match. registration.json records returned status.
4. GET worker-runtime returned actual configured polygon and actual frame health.
5. Real ONNX person detections produced a CRITICAL restricted_zone.entry.detected
   event and violation. Authenticated snapshot HTTP returned snapshot.jpg.
6. The snapshot was visually checked: real people with detection boxes.

Tests:
- Go race suite with real Postgres passes, including actual DB camera-save test.
- Real RTSP integration forces Digest MD5 authentication; wrong password, 404 path,
  no-frame stream and metadata-address negatives do not report verified frames.
- 31 Python worker tests pass, including unauthorized/wrong-site control calls,
  idempotent start, actual loaded model and offline stream not marked online.
- Flutter suite previously passed 67 tests + one opt-in skip; added camera contract
  tests pass. UI response-shape tests use explicit transport fixtures, not proof
  of network access. probe-ui.png renders actual captured backend probe data.
- Web build passes. Analyze has no errors; two unrelated pre-existing warnings.

UI changes: same editable path is used for TEST and SAVE. Dahua defaults to
/cam/realmonitor?channel=1&subtype=0; Hikvision path variants are shown for manual
selection, not all assumed to work. No camera credentials default or hardcode.
SAVE reports DB success separately from start accepted/failure, never promises
first frame. The old snackbar-only SNAPSHOT AUDIT is replaced by WORKER ZONES.
Static 0.2s/15FPS/YOLOv8 claims removed. Zones show worker runtime geometry, not
invented crane zones. No editor is claimed. Inference runtime currently targets
one configured worker/site; wrong site reports unavailable rather than switching.

Deployment requires rebuilding BOTH edged (adds ffmpeg) and ai-worker (adds
private authenticated control API), not just pulling source. Control port 8091 is
NOT published to the host. Existing operator/worker auth separation is retained.
His actual LAN IP, NVR firmware, camera URL, TLS and Docker networking still need
on-machine validation. Do not rewrite a camera LAN IP to host.docker.internal:
that hostname addresses host services, not an arbitrary LAN camera.
