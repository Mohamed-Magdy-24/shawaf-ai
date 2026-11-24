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
- Actual digest RTSP -> guard -> go2rtc -> authenticated SDP -> Chromium: 640x360 received frames. `live/webrtc.json` records received bytes/frame count. `live/webrtc-frame.png` is the stable Flutter player after removing the separate proof video overlay. `live/app-camera-detail.png` was refreshed in the latest pass and shows the actual player. The final API camera-create response now omits the URL entirely; the captured registration JSON predates that small redaction tightening.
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
| Live access denial | Typed 403 now stops fallback and retry in code; API role/site tests | Backend 403 verified | Dedicated real cross-site 403 browser pass now shows ACCESS DENIED, one SDP request and no retry after eight seconds; see live/access-denied.png and live/denial.json |

## Security scope and residual risk

No claim of zero vulnerabilities. An independent adversarial review is still required. Secrets at rest use AES-GCM and the existing non-repo encryption key; protect matching DB and key backups. The browser uses in-memory tokens, so refresh signs out. LAN camera transport is RTSP TCP, not encrypted TLS. Numeric IP-only targets are an intentional restriction. The relay has a bounded capability map and read timeout; capacity/load, long-running cleanup and high-concurrency abuse still require review. Each live media session checks account/version/site/expiry every two seconds; service failure closes its upstream media path. Authentication and database access still require local machine/Docker trust. No real Windows execution, factory test, multi-camera benchmark, long soak, external penetration test or production approval is implied.

## Follow-up to first adversarial review

- Relay leases replace unbounded persistent URL mappings. At most 256 mappings, 64 accepted sockets, 4 sockets per mapping. Explicit release on probe completion/start failure/stop; unused leases expire after 30 seconds, disconnected mappings after 3 seconds; unused or unauthorized mappings retain a bounded lifetime. Active media renews in place only after fresh account/runtime checks, without replacing the transport. Closed mappings release sockets and credential references. These are operational limits, not a multi-camera capacity benchmark.
- Live sessions have 32 global / 4 per-user / 8 per-camera limits and a negotiation bucket (1/second, burst 4). Probe bucket is 1/second, burst 2, with 2 simultaneous probes. Limiter maps have bounded key counts.
- Inventory no longer pre-registers producers. Each authenticated SDP session owns its go2rtc producer and opaque relay capability. Failure releases them immediately. Disconnect/expiry/revocation triggers cleanup; producer deletion is retried and unconfirmed cleanup is logged without secrets. A relay closure still prevents media if gateway deletion is unavailable.
- Relay URLs contain only random capability paths. Upstream sensitive path/query is rebuilt inside the guard. Socket tests confirm upstream reconstruction, no path/query in relay URL, and filtered response controls.
- Logout transaction increments credential version for the whole account and writes revocation. A failed DB write/commit returns failure, not a false successful logout. Retained access and refresh, media and WS become invalid. Logout also disconnects user sockets and burns tickets. This deliberately signs out the account on every device.
- WS tickets contain a session/credential/expiry validation callback, checked before upgrade, after registration and each second. Ticket is omitted from audit metadata; migration strips historical ticket values while keeping audit rows.
- Encryption length is 32 in config, PowerShell and the Python local checker. 24/31/32 boundary tests pass, with no regeneration.
- New real-DB logout test retains a WebSocket and refresh token: socket closes, pending ticket is unusable, refresh returns 401. Separate socket tests cover revoked upgrade and expiry. Real browser logout freezes media bytes and leaves zero session producers. Client disconnect without logout also leaves zero session producers. See live/media-logout-revocation.json, producer-cleanup.json and disconnect-cleanup.json.
- Lifecycle tests cover mapping exhaustion/recovered capacity, expiry, revocation, disconnect, accepted-socket bound, user/camera/global session caps and automatic producer cleanup on failed SDP. Race tests pass for relay, gateway and WS. Final Go tests ran with POSTGRES_DSN pointing at isolated PostgreSQL on 127.0.0.1:55433, database walkthrough, app_runtime role. Missing DSN intentionally fails the integration precondition, it is not a pass or skip.

Reproduce Go tests with a migrated isolated database and explicit POSTGRES_DSN plus EDGED_ENCRYPTION_KEY, then run `cd backend; go test ./...`. Do not point destructive setup/bootstrap tests at production data. The test environment and user factory environment are different.

### Continuous active-lease renewal

The initial lifecycle checkpoint forced active media to stop at 15 minutes; that behavior was rejected and replaced. Current active leases renew in place only after current account/version/revocation/site/expiry checks for viewers, or worker runtime camera-running checks for inference. Idle/disconnected mappings do not renew. A test-only lease setting of 10 seconds was used for an actual combined browser+worker run lasting another 26.007 seconds after baseline: browser frames 18 -> 148, bytes 493698 -> 3702735, peer still connected; same worker camera running+online at 5.01 decoded FPS. No STOP/START/reconnect was used. See live/lease-renewal.json. Subsequent logout still stopped media and removed session producers. This shortened-period test verifies the renewal mechanism, not a 15-minute soak or production uptime.

The player also watches actual inbound-media progress. A stalled feed displays a reconnecting/session-check message and retries rather than leaving a frozen picture labeled live. A failed authorization still shows ACCESS DENIED without retry. The browser screenshot after logout is inspected for a reconnecting/session-check state; canvas text is not reliably represented in body text.

An earlier capture showed RECONNECTING VIDEO / CHECKING YOUR SESSION. The latest final release capture shows STREAM OFFLINE / COVERAGE LOST after logout stopped media, with subsequent SDP requests returning 401. See live/logout-player-state.png. No frozen picture is retained as a live state.

### Response disclosure follow-up

The next review found that RTP-Info could expose camera URLs. The guard now forwards an explicit structured allowlist of RTSP response headers only: numeric CSeq, restricted Session/Transport/Range values, normalized SDP type/length and rewritten opaque Content-Base/Content-Location. Location rejects the response. RTP-Info and all informational/extension headers are omitted. Camera reason phrases are replaced. SDP session titles are normalized, contact/URI/description metadata omitted, URL-bearing unknown metadata rejected, and userinfo-bearing controls fail closed. Regression tests cover synthetic secrets in each URL-bearing header, userinfo and non-control SDP fields, plus a real socket DESCRIBE/SETUP/PLAY exchange. Cleanup deletion failure after three retries remains an explicit operational limitation documented in LOCAL_ADMIN_SETUP.md; the media relay is closed even if a stale producer entry remains.


### Dahua compatibility and metadata follow-up

Validated same-origin SDP track controls now map to bounded per-connection opaque track handles (maximum 32), with their exact camera path and query retained internally for SETUP. This handles a Dahua-style query ending in `&unicast=true/trackID=0` without stripping the track or disclosing it. Default port and explicit :554 compare as the same RTSP origin. A full TCP DESCRIBE/SETUP/PLAY test verifies Digest MD5 on each authenticated request, the exact query-style SETUP URI, quoted `mode="play"`, and absence of camera path/query/credentials/IP in filtered replies. Port equivalence has unit coverage; binding port 554 is not permitted in this test environment, so the socket test uses an ephemeral port.

Upstream request lines have no userinfo. The initial request has no Authorization header, and the guard supplies authentication only after the camera's 401 challenge. Real FFmpeg fixture probe still passes all five stages and decodes H264 640x360 (~5.77 seconds). Full uncached Go suite with real PostgreSQL, relay race tests and go vet pass. The actual combined browser/go2rtc/worker renewal and logout run was repeated after these changes with the numbers above.

Non-SDP response bodies are dropped; an application/sdp media type with parameters is accepted and normalized. SDP origin/connection addresses are normalized, metadata/contact lines are removed case-insensitively, and only known media attributes are retained. Transport source/destination are dropped, quoted play is normalized, and unknown transport fields are ignored without being forwarded. Dot and encoded-dot path traversal is rejected in registered URLs, SDP controls and downstream requests. Public remains omitted, not loosely forwarded. These tests use local protocol fixtures, not a real Dahua IPC-B1A30, Hikvision, NVR or the factory network. Hardware firmware behavior, Windows and long soak/load remain unverified.


### Final camera compatibility and diagnostics check

Transport response parsing also accepts RTP/AVP only when an explicit valid interleaved field establishes TCP, supports a single channel or channel pair, and ignores unknown vendor fields without forwarding them. The Dahua-shaped digest socket exchange includes a parameterized SDP Content-Type and these Transport variants. The real five-stage FFmpeg probe passes H264 640x360 (~5.76 seconds). Full uncached real-DB Go suite, relay race and vet pass again. Relay rejection diagnostics use fixed reason codes only, never raw URL/parser/credential text. Windows/Docker steps for reading those codes and a field-by-field first-camera/CRITICAL-event trial are in docs/operations/LOCAL_ADMIN_SETUP.md. These additions do not substitute for the owner's physical camera or Windows acceptance run.
