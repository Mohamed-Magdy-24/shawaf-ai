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
