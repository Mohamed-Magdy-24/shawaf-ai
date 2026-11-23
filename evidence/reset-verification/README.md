# Clean-start verification, 2026-11-23

Verified for real in a fresh PostgreSQL 14 data directory, with the current Go API executable:
- Fresh initdb, new surveillance database and required roles.
- All seven SQL migrations 00001 through 00007 applied with ON_ERROR_STOP.
- Existing development seed script applied, then reset_local_demo.sql removed all operational seed records.
- verify_empty_local_demo.sql asserted zero rows in 15 tables. Two configured sites and five login operators remained.
- Existing site/user/operator dump and transactional restore succeeded.
- Live /healthz reported SERVING and postgres UP.
- Authenticated camera, employee and violation lists were empty. Analytics totals were zero and camera online state unknown.
- Real JPEG enrollment through the API persisted a worker record, exact photo bytes and a 2048-byte vector. Probe data was then reset again.
- PowerShell 7.4.13 parses reset_local_demo.ps1 without syntax errors.

Not verified here: Docker volume deletion/container builds, the full PowerShell orchestration on Windows PowerShell 5.1, a running ai-worker container, the user's camera/network or any real-camera inference. The script performs ownership checks and prints fresh migration logs, table assertions, container status and API health when run locally. It must stop on errors, not declare success based on these development logs.

No simulator is started. Without RtspUrl the worker has zero streams. With RtspUrl it receives only the supplied startup configuration. Register the same CameraId/SiteId in the UI before expecting persisted events; camera-registry discovery is not implemented in the worker.

Critical recognition limitation: enrollment's stored vector is a SHA-512-derived normalized photo hash, despite its mobilefacenet-v1 database label. No live face model or identity matching reads it. Python events mark subjects UNKNOWN_PERSON or advisory-pending-review. Enrollment is directory/photo storage, not working facial recognition. Do not present it as recognition.
