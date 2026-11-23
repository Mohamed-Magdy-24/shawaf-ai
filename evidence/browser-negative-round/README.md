# Browser control checkpoint, local test database only

Not exhaustive or a release certification. Real Chromium, actual Go API, PostgreSQL, worker and RTSP fixture. The fixture media and generated records are test data, not factory evidence.

Passed: employee create and headerless CSV import display persisted records; alert empty dismissal is blocked; acknowledge and resolve endpoints return 200; inbox and analytics CSV/XLSX downloads; worker-down START returns 503; lower-role video calls return 403 and show access denied.

Revoked and expired test sessions returned 401 on explicit inbox refresh. The UI keeps cached rows with its degraded/offline warning, rather than presenting the request as successful. Session fixtures use the local server's random signing key and an existing local test operator. They do not validate a production login configuration.

Open: actual empty-tenant browser matrix, every wall tile/reconnect/filter, bad import retry detail, and full expired-session navigation. Files named session-* are UI evidence, not proof that cached records were erased.

Fixes in this checkpoint: wire active alert/employee repositories at root; response envelope parsing; optional CSV header; dismissal action synonyms and note validation; await employee dialogs and catch errors; remove CUSTOM chart pill that had no date picker.

Build passes. Flutter suite: 70 passed, 1 skipped. Go HTTP package with local real PostgreSQL passes. Actual Windows provisioning remains untested.
