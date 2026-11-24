-- 03-seed.sql: Local development seed data & app_runtime operational permissions
-- Enforces zero-data-loss and strictly isolated RLS permissions

-- 1. Ensure app_runtime has required DML permissions on all tables
GRANT USAGE ON SCHEMA public TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_runtime;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_runtime;

-- 2. Ensure default factory sites exist
INSERT INTO sites (id, name, location, code, timezone, is_active) VALUES
    ('11111111-1111-1111-1111-111111111111', 'BNF', 'BNF', 'BNF', 'Africa/Cairo', true),
    ('22222222-2222-2222-2222-222222222222', 'RNF', 'RNF', 'RNF', 'Africa/Cairo', true)
ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, location = EXCLUDED.location, code = EXCLUDED.code;

-- Accounts are created only through local one-time bootstrap.

-- No camera, health or zone fixtures are inserted. Add real cameras in the UI.

-- Preserve bootstrap marker against accidental deletion by the runtime role.
REVOKE INSERT, DELETE ON account_installation FROM app_runtime;
