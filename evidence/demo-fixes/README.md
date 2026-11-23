# Demo fix verification, 2026-11-23

The prior analytics HTTP 400 image came from Flutter widget tests, where real HTTP clients receive a synthetic 400. The live request is GET /api/v1/analytics/dashboard?site_id=<selected-site>&range=7D with the authenticated operator Bearer header. The handler accepts that request. The UI now lets authenticated claims choose sites if no selection is available instead of guessing BNF.

A real response exposed a separate rendering defect: repeat-offender department/7-day fields were absent. The response/UI contract is now safe, the 7-day counts are computed, and the sparkline uses real hourly buckets. Missing heartbeats show Unknown, not 100% uptime. Current heartbeat online percentage is not an uptime SLA.

analytics-response.json is captured from a disposable local PostgreSQL integration test after actual ingestion-service event persistence and workflow transitions. It includes development seed rows and test events, not production camera observations. The 1366x768 analytics screenshot renders this exact response through the real widget with no fabricated metrics. This proves API-response rendering, not a camera-to-browser rehearsal on the user's PC.

Reproduce with a migrated development database and POSTGRES_DSN set externally:

    cd backend
    SHAWAF_EVIDENCE_DIR=/tmp/shawaf-evidence go test ./internal/presentation/httpapi -run TestWorkerViolationWorkflowIntegration -count=1
    cd ../mobile-app
    SHAWAF_EVIDENCE_DIR=/tmp/shawaf-evidence flutter test test/analytics_live_evidence_test.dart

The generic fixture screenshot suite no longer generates analytics images with the test HTTP override. Its other fixture screenshots are not live-system evidence.

## Verification and local upgrade

Verified with Flutter 3.41.9 / Dart 3.11.5 and local PostgreSQL 14:
- go test -race ./... passed, including tenant-isolation and real database workflow tests.
- flutter test passed 65 tests; the optional real-data evidence test skips unless SHAWAF_EVIDENCE_DIR is supplied. It passed separately with the captured database response.
- flutter build web passed. The old WebRTC package's JS interop also blocked compilation, so flutter_webrtc and web_socket_channel were updated together.
- flutter analyze has no errors. Existing warnings remain in overview_page.dart (unnecessary null comparison) and system_diagnostics_page.dart (unused import), plus lint notices.
- Native export test writes and reads exact bytes on Linux. A headless Chrome test compiled the actual export_web.dart module and confirmed the blob/anchor download preserves the exact CSV bytes and filename.
- The Windows executable, Windows Downloads path, real RTSP camera/network and complete camera-worker-to-browser flow are not verified here.

For an existing Windows local database, from the repo root after git pull:

    powershell -ExecutionPolicy Bypass -File .\scripts\apply_demo_migrations.ps1
    docker compose -f deploy/docker-compose.local.yml up -d --build edged
    cd mobile-app
    flutter pub get
    flutter run -d chrome

Do not delete Docker volumes. New installs get migrations 00006 and 00007 automatically; existing databases need the script above. It is safe to rerun. Keep the configured database credentials outside the repo. If the demo normally uses a Windows app, use flutter run -d windows after the same database upgrade.

Before the manager's demo: trigger a real camera event, check the persisted inbox row and snapshot, acknowledge then resolve, reload analytics, and open a downloaded CSV/XLSX on that exact machine. These last device/network checks remain required, not claimed complete by the tests above.

Snapshot follow-up: alert detail now loads actual authenticated image bytes through /api/v1/violations/{id}/snapshot, with honest loading/missing/error states. The endpoint uses the persisted record, tenant claims and a canonical file path confined to the tenant evidence folder. No invented detection box remains. Severity/zone/confidence absent from the violation response display Unknown. Worker SNAPSHOT_BASE_DIR now points at the shared evidence volume; rebuild ai-worker along with edged to apply it. Existing snapshots written outside that volume remain unavailable, not fabricated.
