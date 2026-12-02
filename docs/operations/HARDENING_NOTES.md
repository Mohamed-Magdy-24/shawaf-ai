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
The production overlay requires a verified connection: `POSTGRES_SSLMODE=verify-full` with a CA file
(`secrets/postgres_ca.crt`). `EDGED_REQUIRE_DB_TLS=true` makes edged refuse to start with anything weaker,
including a full `POSTGRES_DSN`. `POSTGRES_HOST` must match the name in the database certificate. The production
database needs its server certificate provisioned before this overlay is used.

## WebSocket ticket

The ticket is single-use, lasts 30 seconds and is bound to its site. Browsers cannot set headers on a WebSocket,
so it stays in the query string. Caddy (the proxy in use) replaces `ticket` with `REDACTED` in every log line,
including upstream error lines. The nginx example config does the same for its access log. edged does not log
query strings.

## Rate limiter

The table is split into 16 shards of 256 clients, each with its own lock. A new client costs at most 8 map
reads. Throttled clients are never evicted, so a flood of fake addresses cannot reset a lockout. When a shard is
full of throttled clients, new clients share one small overflow bucket instead of being refused outright; a
sustained flood can still drain that bucket. IPv6 clients are grouped by /64. The client address comes from
`X-Forwarded-For` only when `EDGED_TRUST_PROXY=true` and the peer is a private or loopback address.

## Model files in git

Five small `.onnx` files under `data/models` are tracked in git. They stay for now so a fresh checkout runs.
Moving them to release assets with checksums is a later step.

## CI database passwords

The passwords in `.github/workflows/ci.yml` belong to throwaway service containers that exist only for one run.
They protect no real data. Moving them to repository secrets is the user's decision.
