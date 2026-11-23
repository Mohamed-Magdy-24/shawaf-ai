# Full-app audit, IN PROGRESS, not a release pass

Baseline camera unit b227b41. Subsequent working tree changes are NOT pushed,
NOT approved and NOT fully verified. No blanket 100%/zero-vulnerability claim.

| Screen/control | Real source/action | Good path evidence | Bad path evidence | Current verdict |
|---|---|---|---|---|
| Login/logout | auth/login, sessions, auth/logout | Existing API/session tests | Missing/invalid/revoked bearer tests | Wired; full browser walkthrough pending |
| Site selector/list | authenticated sites + SiteCubit | Existing actual DB/API tests | Site isolation suite | Wired; inactive label fixed locally |
| Dashboard | metrics + alerts/cameras/employees | Prior real analytics evidence | Network/auth error states | False online/secure/dispatch copy removed locally; detailed verification pending |
| Live control | real WebRTC negotiation; camera selection/navigation | Player widget tests only | Offline/reconnect widget tests | Camera unit removed static 0.2s/YOLOv8/FPS and fake capture; actual go2rtc live view NOT established |
| Camera wall | stream list/player | Widget tests | Offline widget tests | Live end-to-end playback pending |
| Single camera TEST | actual backend DNS/TCP/DESCRIBE/digest/ffmpeg frame | Real RTSP Digest MD5/H264 integration | 404/auth/no-frame/metadata negatives | Functional, security blocked pending redirect handling |
| Single camera SAVE | DB RegisterCamera | Actual Postgres row test | Nil registry failure | Changed locally to inventory ONLY, no auto-start; needs new full integration |
| START/STOP inference | explicit backend action -> private worker control | Real start path from camera unit | Unauthorized/wrong-site/model/cap tests in progress | Dedicated token/cap/local explicit actions unpushed; not release ready |
| Camera detail reconnect | recreate real WebRtcViewport | Not yet user-tested | Not yet user-tested | Replaced fake SDP-renegotiated snackbar locally |
| NVR list/add/channels | existing NVR DB + manual channel rows | Not yet verified end to end | Partial failure handling coded, unverified | New local manual channel form; NO ONVIF discovery claim, NO auto-start |
| Worker zones refresh | actual private worker runtime | Actual captured runtime response render test | Missing client/unreachable state | Functional camera unit, no editor; token changes need revalidation |
| Inbox refresh/filter/detail | persisted violations | Existing DB workflow integration | Conflict/unauth cases | Wired, full browser walkthrough pending |
| Acknowledge/dismiss/resolve | atomic persisted event+violation | Real Postgres transitions | Stale transition conflict | Existing pass, UI good/bad reconfirm pending |
| Snapshot | authenticated persisted file | Real RTSP-generated JPEG served HTTP 200 | Unauthenticated test exists | Cross-site/traversal dedicated tests still required |
| CSV/XLSX exports | reports API + actual bytes | Prior API/native/browser byte tests | Error UI exists | New full-app live walkthrough pending |
| Analytics filters | actual dashboard API | Prior real API render | auth/network errors tested partially | Range controls and every text value audit still pending |
| Employees enroll/list/import | real API and DB; SHA512 placeholder NOT biometric | Prior real enrollment persistence test | Invalid payload/permissions need further tests | Real face recognition absent; import preview only counted lines, not validation |
| Presence/profile | stored API records | API source wiring | Unknown/empty state | Removed live-recognition claim locally; no identity runtime |
| Diagnostics refresh | healthz actual DB ping/uptime | Not yet interactive-tested | Timeout UI implemented | Replaced fake service metrics locally; health/metrics fake counters removed locally |
| Settings/users | no user/policy edit API UI | Not applicable | Explicit unavailable | Fabricated session/policy widgets removed locally |
| Audit screen/export | no connected audit viewer | Not applicable | Explicit unavailable | Hardcoded ledger and snackbar export removed locally |
| Security test buttons | previously snackbars only | Not applicable | Explicit unavailable | Simulated RBAC/offline actions and guarantees removed locally |

## Security blockers before another release
- Redirect and secondary target control for ffmpeg/go2rtc is NOT closed.
- Same target policy must be tested across probe/register/start and redirects.
- Dedicated worker-control token, internal-interface bind, resource caps added
  locally but await full runtime validation and deployment setup instructions.
- Camera URL credentials still plaintext in DB; UI must state this limitation.
- Query-string log/response scrubbing added locally, needs regression tests.
- Snapshot cross-tenant/path traversal dedicated runtime tests pending.
- Secret defaults being replaced by required environment values; rollout must
  explain setup and may not silently break the user's existing reset path.
- LAN and loopback are intentionally permitted camera networks. This is not a
  general SSRF-safe internet fetcher or production security certification.

## Latest checkpoint 16:53 EET
- Go -race all packages with actual Postgres: PASS.
- Python worker: 41 PASS, includes dedicated-token separation/cap/target/query cases.
- Flutter: 70 PASS, 1 opt-in skip; web release builds.
- New actual camera chain proves save does NOT start; explicit start, real decode,
  event+violation+JPEG, explicit stop then empty runtime PASS. Captured files here.
- Snapshot actual DB handler tests: foreign tenant, absolute, parent traversal,
  sibling tenant path and symlink escape denied (404).
- Gateway proxy now ONLY uses tenant-prefixed keys, with regression test PASS.
- Registration now reports registered against go2rtc 1.9.15 after fixing its empty-stream YAML. Not a WebRTC playback pass.
- No push. NVR full flow, browser pixels/control walkthrough and final security
  diff review remain. Tests do not substitute for those checks.

## Checkpoint packaging
This is a reviewable implementation checkpoint, not release approval. NVR manual
form and unavailable-page changes compile and pass the existing widget suite,
but NVR whole-flow and changed-screen pixel inspection remain pending.

## Follow-up checkpoint
- Required dispatcher secret and loopback-only host publishing added.
- Config.Load rejects missing/placeholder signing, encryption and service
  credentials, with legacy aliases and file secrets retained. No generated
  replacement for existing DB/encryption values is silently applied.
- `deploy/LOCAL-SECRETS.md` explains preserving current keys and adding independent
  control/dispatcher secrets. Preflight checker rejects the shipped template and
  accepts transient generated values. Shell init smoke test uses psql stub only;
  not claimed as an actual new DB initialization proof.
- Actual Chromium login exposed initial camera/alert/staff loads never firing.
  Navigation shell now loads these for the selected site after mount/site change.
- Removed embedded quick-admin login and remaining fabricated Cameras crypto,
  zero-egress, fixed-FPS/sparkline and empty-timeline compliance claims.
- Real DB tests now cover NVR save/encrypted roundtrip, role/port negatives,
  foreign tenant lookup; inventory health has actual current/stale heartbeat tests.
- Browser manual NVR empty-selection rejection then two-channel save passed.
- Browser RTCPeerConnection through authenticated gateway decoded real 640x360
  video. Downloaded go2rtc 1.9.15, not the user's pinned Docker deployment.
- Flutter player buttons and every control's good/bad browser behavior remain
  incomplete. Detailed caveats are in browser/README.md. No overall demo pass.

## Visible player and provisioning continuation
- Flutter viewport pixels now visibly show the live RTSP test image after video
  readiness; current-camera ID asserted. Good-path buttons START/STOP/reconnect
  exercised with actual runtime checks. Failure combinations still incomplete.
- NVR spacing desktop screenshot inspected, readable separated fields/buttons.
- Provisioning draft reviewed: preserve unchanged env lines, alias only missing
  canonical keys; dispatcher disable tolerates absent role; uses LF SQL helper
  instead of native nested shell quoting; waits for DB/API readiness; flags
  known seeded login names. Does not audit arbitrary default password hashes.
- PowerShell parser and Linux PowerShell ValidateOnly tests pass with legacy
  fixture and missing/placeholder negative; no file mutation in ValidateOnly.
- Actual Windows PowerShell 5.1/Docker provisioning not verified. Commands and
  limitations in deploy/windows/README.md. No automatic operational-data reset.
