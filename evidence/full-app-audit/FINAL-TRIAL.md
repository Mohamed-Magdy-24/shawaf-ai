# Supervised local trial, not full production approval

## Commands, from PowerShell in the existing checkout

```powershell
git pull --ff-only
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy\windows\provision-local.ps1
docker compose --env-file .env -f .\deploy\docker-compose.local.yml ps
Invoke-RestMethod http://127.0.0.1:8080/healthz
Set-Location .\mobile-app
flutter run -d chrome --dart-define=API_BASE_URL=http://127.0.0.1:8080 --dart-define=WS_BASE_URL=ws://127.0.0.1:8080/api/v1/ws
```

Stop if provisioning fails. Do not run a database reset to fix a provisioning
failure. Existing records are retained. No camera inference starts automatically.

## Cautions

1. Use a simple existing .env with one KEY=value per line. No multiline values,
   shell expansion or complex dotenv tricks. Missing existing database/encryption
   secrets cannot safely be invented; provisioning stops if those are absent.
2. The script creates a private .env backup under .local-backups. It contains
   secrets. Do not upload, share or commit it. Existing database/encryption values
   are preserved; only missing new/alias values are appended.
3. Expect downtime while PostgreSQL and application containers are recreated and
   images build. Docker must be running. Ports bind only to this computer.
4. Use one trusted fixed-IP camera on an isolated camera network for this trial.
   Save inventory, then explicitly START INFERENCE. PC capacity is not measured.
5. RTSP redirects are not fully blocked. A malicious camera source can redirect
   connections to other reachable hosts and may forward camera credentials.
6. Camera RTSP URLs still store passwords in the local database. Protect that
   database, disk and backups. NVR appliance password encryption does not encrypt
   camera URLs. Known seeded login names are flagged, not automatically rotated.
7. Windows PowerShell 5.1/Docker provisioning has not been executed in this latest
   check. PowerShell parser, Linux PowerShell fixture/mocked flow tests passed.

## Screen evidence

Verified means the listed scope only, not every possible button or error.

| Screen | State | Evidence and limits |
|---|---|---|
| Login | Verified locally | Real Chromium login/API; invalid login observed; embedded quick-admin removed |
| Overview | Verified basic rendering/data load | Live API-backed navigation and pixels; every dashboard calculation not exhaustively audited |
| Cameras | Verified local inventory/health | Real DB current/stale heartbeat tests, rendered list; no fake encryption/egress/sparkline |
| Add camera | Verified local API/probe/save | Actual authenticated RTSP decode; save does not start worker; UI contract positive/negative tests |
| Camera detail player | Verified local good path | Real Flutter pixels show 640x360 test stream; repeated twice with current-camera assertion; MAIN REQUEST label, no fake 1080p |
| Camera START/STOP/reconnect | Verified local good path | Browser clicks and actual worker runtime start/empty stop; every bad-state combination not verified |
| NVR inventory/channels | Verified manual save scope | Empty selection rejected; two selected channels saved through UI; real DB encryption/role/port/site tests; physical NVR decode not verified |
| Worker zones | Verified data/unavailable states | Actual worker runtime polygon and unreachable state, no invented zones; no zone editor |
| Live control / camera wall | Basic navigation only | Rendered, camera detail transport proven separately; every tile/control not verified |
| Violations/inbox/detail | API workflow verified | Real DB acknowledge/resolve/conflict; actual snapshot and tenant/traversal negatives; every browser action not rechecked |
| Analytics/export | API/widget verified | Real dashboard and CSV/XLSX checks from earlier unit; current page rendered; every range/browser download not rerun |
| Employees/enrollment/import | Partial | Earlier real persistence proof and UI rendering; no real face recognition; all import edge cases not verified |
| Presence/profile | Stored records only | Not real identity tracking; recognition unavailable |
| Sites | Basic navigation/render verified | Actual site selection/list source; all controls not exhaustively tested |
| Diagnostics | Verified basic health | Real PostgreSQL/uptime response and refresh screen; other service metrics explicitly unmeasured |
| Settings/users | Unavailable | No implemented policy/user administration UI |
| Audit ledger/export | Unavailable | Fabricated ledger/export removed |
| Security interactive tests | Unavailable | Simulated actions removed; endpoint security tests separate |

## Latest repeatability

Two successive fresh Chromium runs selected distinct current cameras, waited for
video readiness, decoded 640x360 with readyState 4, and captured actual Flutter
viewport pixels. Both player-repeat screenshots were inspected. START/STOP and
reconnect runtime checks passed. Prior CONNECTING screenshots were premature and
are not the final result. This does not prove physical camera, Windows, WAN ICE,
long-running stability or every failure path.
