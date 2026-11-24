# Account and camera hardening verification, 2026-11-24

Candidate evidence, not production certification. Tests ran on an isolated Linux-hosted runtime, not the user's machine. Earlier evidence directories describe earlier code and must not be read as proof of this candidate.

## Automated and integration checks

- `go test ./...` with real app_runtime PostgreSQL connection: passed. Includes account password reset rejecting old access/refresh, lockout, encrypted URL storage, NVR secret roundtrip, site isolation and redirect filters.
- Flutter: 70 passed, 1 skipped. Release web build passed. Analyzer has 42 warnings/info, no errors. It is not lint-clean.
- Python worker: 41 passed. Direct camera destinations rejected; only the internal guarded relay is accepted.
- New empty DB: all migrations + local seed produced 0 operators, 0 legacy users, 0 cameras. First bootstrap passed, second rejected. Reapplying account migration retained the new admin.
- Existing isolated DB: admin creation, operator creation, operator admin API 403, disable invalidating access, password reset invalidating access and refresh, old password failing/new working passed.
- PowerShell 7 parser and stubbed Docker fixture: fixed non-secret argv and JSON stdin passed. No actual Windows 5.1/Docker Desktop execution.
- Guard socket test: malicious 302 not forwarded to downstream, second trap target not contacted. Unit tests cover off-origin SDP/control rejection and hostname rejection.
- Actual digest RTSP fixture -> guard -> FFmpeg probe: all five stages passed, decoded H264 640x360.
- Actual digest RTSP -> guard -> go2rtc -> authenticated SDP -> Chromium: 640x360 received frames. `live/webrtc.json` records received bytes/frame count. `live/webrtc-frame.png` is the stable Flutter player after removing the separate proof video overlay. `live/app-camera-detail.png` was captured too early and shows CONNECTING, not success. The final API camera-create response now omits the URL entirely; the captured registration JSON predates that small redaction tightening.
- Actual worker START/STOP/reconnect through release Flutter controls passed. A saved camera never automatically starts inference.
- Disable during real WebRTC: sampled received bytes stopped, then remained unchanged across three seconds after a four-second settling interval. See `live/media-revocation.json`.
- Login and account screenshots were visually inspected. No page errors, localStorage or sessionStorage keys in the account browser pass.

## Whole-app state coverage

| Area | Good state exercised | Bad states exercised | Remaining boundary |
|---|---|---|---|
| Login | Actual admin/operator login | Empty, malformed, wrong credentials in browser; disable, lockout, reset/API expiry in integration | Session-expired visual redirect and locked UI screenshot not re-exercised on final release |
| Accounts | List/create in browser; reset/disable/enable in API | Operator 403, invalid form, repeat bootstrap | Failed create retains form in code; full final browser failed-save/reset matrix not run |
| Cameras/NVR | Save in DB; real digest probe; actual player; manual worker start/stop | Wrong role/site, bad port, failed stream/worker in tests | Actual Dahua factory network, all vendor paths and NVR channel combinations not run |
| Overview/sites | Screens opened against real API; existing test metrics | Empty/error handling in code/tests | No exhaustive final browser outage matrix |
| Staff | Prior real enroll/import + current DB/API tests; screen opened | Prior bad import/permission checks | Placeholder vectors are not biometric recognition; final full visual form matrix incomplete |
| Alerts/inbox | Prior real acknowledge/resolve/export; current workflow tests; screen opened | Test action validation and permission checks | Final every-action outage browser matrix incomplete |
| Analytics | Screen opened; test data/API | Error mapping checked in code | No load/scale proof |
| Diagnostics/wall/zones | Screens opened; real runtime/worker controls | Prior worker-down case; final tests | Every empty/loading/error permutation not re-run in final browser |
| Live access denial | Typed 403 now stops fallback and retry in code; API role/site tests | Backend 403 verified | Final browser ACCESS DENIED pixels still need a dedicated pass |

## Security scope and residual risk

No claim of zero vulnerabilities. An independent adversarial review is still required. Secrets at rest use AES-GCM and the existing non-repo encryption key; protect matching DB and key backups. The browser uses in-memory tokens, so refresh signs out. LAN camera transport is RTSP TCP, not encrypted TLS. Numeric IP-only targets are an intentional restriction. The relay has a bounded capability map and read timeout; capacity/load, long-running cleanup and high-concurrency abuse still require review. Each live media session checks account/version/site/expiry every two seconds; service failure closes its upstream media path. Authentication and database access still require local machine/Docker trust. No real Windows execution, factory test, multi-camera benchmark, long soak, external penetration test or production approval is implied.
