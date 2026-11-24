# Source-to-change ledger

Each row: practice, where it comes from, the change made in this repo, the license position, and the evidence. No third-party code was copied. Practices are re-implemented from public documentation and standards.

| Practice | Origin | Change in Shawaf | License | Evidence |
|---|---|---|---|---|
| Sites and cameras are operator data, never seeded | VMS products (Milestone XProtect, Genetec, Frigate) all start empty and add devices from the UI | Migration 00009, `POST /api/v1/sites`, worker binds its site at first start, no BNF/RNF defaults, no fixed camera id in compose | Concept only | Go tests on real Postgres 16: fresh DB has 0 sites, DB with a camera keeps its site; pytest 42 pass |
| Forward-only, idempotent migrations | Flyway/Liquibase practice | 00009 and 00010 never edit applied migrations; run twice with no error | Concept only | Applied twice on Postgres 16, 25 event partitions, 6 indexes |
| Time partitions created ahead of time, indexes for real queries | PostgreSQL partitioning docs, TimescaleDB retention practice | 00010 creates 24 months of `events` partitions and 6 indexes (incident history, audit trail, ticket and outbox cleanup, dead letters) | Concept only | Same run; skips months whose rows already sit in `events_default` |
| Fail fast on missing config, no implicit localhost | Twelve-Factor App, config section | `config.Load` errors without DB host or go2rtc URL; bench needs `BENCH_BASE_URL` | Concept only | `TestLoadFailsFastWithoutHostOrGo2RTC` |
| Least privilege containers | CIS Docker Benchmark 5.x | `cap_drop: [ALL]` and `no-new-privileges` on edged, ai-worker, go2rtc | Concept only | YAML parsed; NOT run under Docker here (see open items) |
| Strict token validation, no error text to clients, CORS allow-list, body limits | OWASP ASVS V3, V7, V13 | Earlier pass (commit aa60669) | Concept only | `security_hardening_test.go` |
| SSRF guard incl. IPv6 ULA | OWASP SSRF cheat sheet | Earlier pass | Concept only | rtspguard tests |
| Static analysis and vulnerability scan in CI | Go and Flutter tooling | CI runs `go vet`, `govulncheck`, `flutter analyze` | Tools are BSD/MIT | `go vet` clean; `flutter analyze` 0 errors, 0 warnings |
| Design tokens only, no inline colors | Material and enterprise design-system practice | 60+ inline `Color(0x..)` replaced with `AppColors` tokens, identical hex values | n/a | `flutter analyze` 0 errors, `flutter test` 71 pass, 1 skipped; no literals left outside theme files |
| Authenticated service-to-service gRPC | gRPC auth guide, OWASP ASVS V4 | Shared token was never checked by the server. Added constant-time auth interceptor, panic recovery, 1 MB message cap, 128 stream cap, keepalive policy; empty token refused at start | Concept only | `grpcserver/server_test.go` |
| Validate events at the boundary | OWASP input validation | `ErrInvalidEvent`: severity, type, lengths, confidence 0-1, no future timestamps | Concept only | `ingestion_validation_test.go` |
| Backpressure and safe retry | Transactional outbox, at-least-once delivery practice | Storage errors map to `Unavailable`; worker bounded retry queue with backoff; deterministic event ids dedupe retries; outbox stop idempotent, delivery timeout, `attempts` now persisted on FAILED (bug), catch-up after listener reconnect | Concept only | `outbox/dispatcher_test.go` (real DB, 6 concurrent workers, no double delivery); `test_reliable_delivery.py` |
| Load test on real Postgres | Capacity testing practice | 1500 events, about 1070 events/s with -race, duplicate retry storm deduplicated, none lost | n/a | `postgres/ingest_load_test.go` |
| Import/export hardening | OWASP CSV injection, ASVS V12 | 2 MB / 5000-row import caps, no fake embeddings stored, CSV/XLSX formula neutralised, 366-day range cap, exports return errors instead of partial files, employee export and dashboard offender names read under site RLS, `POST /violations` admin-only with field limits | Concept only | `analytics_hardening_test.go`, `employee_import_test.go` |
| rtspguard refuses loopback and self targets, recovers panics | OWASP SSRF | Test-only allow flag | Concept only | `rtspguard/*_test.go` |
| Dependencies | govulncheck | excelize 2.11.1, grpc 1.85.0, x/net 0.63.0, `toolchain go1.26.11`; binary scan shows no remaining advisories on that toolchain | n/a | govulncheck -mode=binary |
| Opt-in non-root containers | CIS Docker 4.1 | `deploy/docker-compose.nonroot.yml` with idempotent evidence-volume chown to 10001 | Concept only | YAML valid; NOT run under Docker |
| Events carry only the reported model identity | Data provenance practice | Backend no longer defaults to a named model/version | n/a | `TestSubmitEventDoesNotInventModelIdentity` |
| Tenant-scoped lookup by id | OWASP ASVS V4 | Violation get/transition search only the caller's sites; other sites return 404 (was 403 after a cross-site scan) | n/a | `TestGetViolationIsScopedToCallerSites` |
| Bounded, invalidated cache | Cache design practice | Presence cache capped at 256 entries, purged on employee changes; TTL 500 ms | n/a | `TestPresenceCacheStaysBounded` |
| No built-in operator inputs | Review finding | Add-camera form has no prefilled FPS, vendor, channel or path; server requires fps 1-60 and a stream path; no `COALESCE(...,15)`; migration 00011 drops the column default; legacy NULL shows "not set" | n/a | `camera_input_requirements_test.go`, `camera_fps_not_set_test.dart` |
| Admin-only probe, bounded | OWASP SSRF | Probe needs admin, numeric port 1-65535, 6 s timeout | n/a | `TestProbeIsAdminOnlyAndValidatesPort` |
| Recurring partition maintenance | PostgreSQL partitioning docs | `ensure_event_partitions(n)` SECURITY DEFINER function (00011); edged calls it on start and daily; 36 months ahead | Concept only | `partitions_test.go` |
| Bench has no implicit site | Twelve-Factor | `-site-id` or `BENCH_SITE_ID` required | n/a | build |

## Left out on purpose
- Copying code from Frigate (MIT), ZoneMinder (GPL) or Shinobi: not needed and GPL would infect the project.
- Rewriting the 15 `setState` files into Cubits: they hold local form and refresh state; data already flows through Cubits and repositories. A rewrite without a device test run is more risk than value.

## Open items (not verified here)
- Steps for the user: (1) build the images with Docker; (2) `docker compose -f deploy/docker-compose.yml -f deploy/docker-compose.nonroot.yml up` and follow docs/operations/NONROOT_CONTAINERS.md; (3) run against the real Dahua camera on Windows and confirm the worker, WebRTC and evidence writes.
- Known, not changed: ingestion default rule id `spatial_polygon_v1`. The python worker now has no model-id fallback: it reports the model file stem and `sha256:<12>` of the file, and refuses to start without a real model (exit 2; `ModelNotAvailableError`).
- The Docker hardening was not run under Docker in this environment.
- `govulncheck` reports standard library advisories fixed in a newer Go 1.26 patch than the one in this sandbox; the Docker builder image must be rebuilt on the latest 1.26 patch (CI now fails on this).
- Real Dahua camera, Windows, WebRTC/ICE: only the user's machine can prove these.
- Old demo data and unverifiable reports were removed from `evidence/` and `VERIFICATION_EVIDENCE/`. `evidence/` keeps only the camera-runtime, reset and worker-frame captures (no seeded BNF rows).
