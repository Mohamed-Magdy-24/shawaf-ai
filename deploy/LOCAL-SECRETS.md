# Existing local installation, no reset or key rotation

Do not delete `.env`, regenerate all keys, or reset the database for this update.
Back up `.env` privately and keep its permissions restricted. Do not send it in chat.

1. Preserve the existing database passwords exactly. These must still match the
   existing PostgreSQL roles. Changing an environment value does not alter a role.
2. If only legacy `JWT_SECRET`, `TOKEN_SIGNING_KEY`, or `ENCRYPTION_KEY` exists,
   copy that existing value exactly into `EDGED_JWT_SECRET`,
   `EDGED_TOKEN_SIGNING_KEY`, or `EDGED_ENCRYPTION_KEY`, respectively. Do not
   regenerate the encryption key: existing NVR records depend on it.
3. Add missing `WORKER_CONTROL_TOKEN` as a new, independent random 32-byte hex
   value. Do not reuse any ingestion token. Add a separately generated
   `POSTGRES_DISPATCHER_PASSWORD` if it was never configured. Existing dispatcher
   roles are not rotated by this init script; rotate any formerly default role
   through a deliberate database administration step, not by resetting data.
4. Fill other missing secrets named by `.env.example` using independent random
   values. Preserve all existing non-placeholder values. Placeholders are not keys.
5. Run `python scripts/check_local_secrets.py .env`, then
   `docker compose --env-file .env -f deploy/docker-compose.local.yml config --quiet`.
   Do not paste unredacted config output: it includes secrets.
6. Resolve any check failure before build/start/reset. The reset script does not
   provision secrets or rotate database roles. API, gRPC, RTSP relay and database
   host ports now bind only to 127.0.0.1.

Generate new values locally with a cryptographically secure generator, for
example `python -c "import secrets; print(secrets.token_hex(32))"`. Copy directly
into the local configuration, not chat. Keep the operator's current encryption
and DB values even if a migration requires additional secrets.

RTSP redirect restriction: trusted fixed-IP cameras on an isolated camera
network only, with a tested host-level camera destination allowlist for stronger
protection. The application does not disable every RTSP redirect.
