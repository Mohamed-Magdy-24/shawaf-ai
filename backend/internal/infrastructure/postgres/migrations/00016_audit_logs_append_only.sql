-- 00016_audit_logs_append_only.sql: the audit trail can be written and read, never edited or removed
-- by the application role. Only a migration (owner role) may change history, for example to redact a secret.
-- Why no row level security here: audit_logs, outbox, users and operators are global tables. Login has no
-- site yet, the admin audit view spans sites, and the outbox dispatcher runs across sites, so a per-site
-- policy would block those legitimate paths. The audit table is protected by privilege instead.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_runtime') THEN
    REVOKE UPDATE, DELETE, TRUNCATE ON audit_logs FROM app_runtime;
  END IF;
END $$;
