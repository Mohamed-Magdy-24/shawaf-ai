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

## Left out on purpose
- Copying code from Frigate (MIT), ZoneMinder (GPL) or Shinobi: not needed and GPL would infect the project.
- Rewriting the 15 `setState` files into Cubits: they hold local form and refresh state; data already flows through Cubits and repositories. A rewrite without a device test run is more risk than value.

## Open items (not verified here)
- The Docker hardening was not run under Docker in this environment.
- `govulncheck` reports standard library advisories fixed in a newer Go 1.26 patch than the one in this sandbox; the Docker builder image must be rebuilt on the latest 1.26 patch (CI now fails on this).
- Real Dahua camera, Windows, WebRTC/ICE: only the user's machine can prove these.
- Two `AppColors` classes exist (`core/theme` and `core/constants`); merging them is a follow-up.
- Old demo data and unverifiable reports were removed from `evidence/` and `VERIFICATION_EVIDENCE/`. `evidence/` keeps only the camera-runtime, reset and worker-frame captures (no seeded BNF rows).
