-- 05-seed.sql: app_runtime operational permissions (no data is seeded)
-- Enforces zero-data-loss and strictly isolated RLS permissions

-- 1. Ensure app_runtime has required DML permissions on all tables
GRANT USAGE ON SCHEMA public TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_runtime;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_runtime;

-- 2. No sites are seeded. The IT admin creates every site in the app (POST /api/v1/sites).

-- Accounts are created only through local one-time bootstrap.

-- No camera, health or zone fixtures are inserted. Add real cameras in the UI.

-- Preserve bootstrap marker against accidental deletion by the runtime role.
REVOKE INSERT, DELETE ON account_installation FROM app_runtime;
