# Hardening notes

## HTTP layer split (planned, not started)

The server is one struct (`httpapi.Server`) with a long route switch in `routes.go`. The split goes in small
phases. Each phase must keep the route characterization tests (`routes_characterization_test.go`) and the
existing handler tests green before the next one starts.

1. Pin behaviour: characterization tests for every site sub-route (done for anonymous access; extend per
   resource before moving it).
2. Move the route table out of the switch into a table of path, method and handler, one resource at a time,
   starting with the read-only analytics resources.
3. Group the 50 `Server` fields into small dependency structs per area (auth, cameras, analytics, live view),
   passed to the handlers that need them.
4. Replace the package-level limiters with fields on those structs.
5. Read environment settings once at start into the config, not on each request.

## Database transport

Local single-PC runs keep the database on a private container network with `sslmode=disable` (the default).
The production overlay sets `POSTGRES_SSLMODE=require` and `EDGED_REQUIRE_DB_TLS=true`; edged refuses to start
if the mode is weaker. The production database must have TLS certificates provisioned before that overlay is used.

## WebSocket ticket

The ticket is single-use, lasts 30 seconds and is bound to its site. Browsers cannot set headers on a WebSocket,
so it stays in the query string. The nginx access log replaces its value with `REDACTED`. edged does not log
query strings. Caddy writes no access log unless one is added; if one is added it must redact `ticket`.

## Rate limiter

Throttled clients are never evicted to make room, IPv6 clients are grouped by /64, and the client address
comes from `X-Forwarded-For` only when `EDGED_TRUST_PROXY=true` and the peer is a private or loopback address.

## Model files in git

Five small `.onnx` files under `data/models` are tracked in git. They stay for now so a fresh checkout runs.
Moving them to release assets with checksums is a later step.

## CI database passwords

The passwords in `.github/workflows/ci.yml` belong to throwaway service containers that exist only for one run.
They protect no real data. Moving them to repository secrets is the user's decision.
