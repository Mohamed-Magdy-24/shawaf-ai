-- 00003_operators_and_sessions.sql: Operator Accounts, Role-Scoped Sites, and Token Revocation
-- Governs: ORDER 2 (Operator Identity & Auth Hardening), CTO Review Recommendation #2

-- 1. Operators Table (Minimal global reference table)
CREATE TABLE IF NOT EXISTS operators (
    id UUID PRIMARY KEY,
    username VARCHAR(64) UNIQUE NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    display_name VARCHAR(128) NOT NULL,
    role VARCHAR(32) NOT NULL, -- corp_admin, security_manager, factory_operator, senior_management
    allowed_sites TEXT[] NOT NULL DEFAULT '{}',
    disabled BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- 2. Revoked Tokens Table (For instantaneous session termination upon operator disable or logout)
CREATE TABLE IF NOT EXISTS revoked_tokens (
    token_id VARCHAR(64) PRIMARY KEY, -- JWT jti claim
    operator_id UUID NOT NULL,
    revoked_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_revoked_tokens_exp ON revoked_tokens(expires_at);

-- 3. Seed Default Enterprise Operators (All passwords initialized to 'AdminPassword123!')
-- Hash generated via argon2id (m=65536, t=3, p=4)
INSERT INTO operators (id, username, password_hash, display_name, role, allowed_sites, disabled) VALUES
    ('10000000-0000-0000-0000-000000000001', 'admin_corp', '$argon2id$v=19$m=65536,t=3,p=4$2dlbQGJ5+bwwXKiJXY+x+Q$vD95L7DhgjK8bcf/FDYaYV9K9uKObrczjJ3K70lyFr4', 'Corporate System Administrator', 'corp_admin', '{"11111111-1111-1111-1111-111111111111","22222222-2222-2222-2222-222222222222"}', false),
    ('10000000-0000-0000-0000-000000000002', 'sec_mgr_bnf', '$argon2id$v=19$m=65536,t=3,p=4$2dlbQGJ5+bwwXKiJXY+x+Q$vD95L7DhgjK8bcf/FDYaYV9K9uKObrczjJ3K70lyFr4', 'BNF Security Control Lead', 'security_manager', '{"11111111-1111-1111-1111-111111111111"}', false),
    ('10000000-0000-0000-0000-000000000003', 'sec_mgr_rnf', '$argon2id$v=19$m=65536,t=3,p=4$2dlbQGJ5+bwwXKiJXY+x+Q$vD95L7DhgjK8bcf/FDYaYV9K9uKObrczjJ3K70lyFr4', 'RNF Security Control Lead', 'security_manager', '{"22222222-2222-2222-2222-222222222222"}', false),
    ('10000000-0000-0000-0000-000000000004', 'op_bnf_01', '$argon2id$v=19$m=65536,t=3,p=4$2dlbQGJ5+bwwXKiJXY+x+Q$vD95L7DhgjK8bcf/FDYaYV9K9uKObrczjJ3K70lyFr4', 'BNF Shift Safety Operator 01', 'factory_operator', '{"11111111-1111-1111-1111-111111111111"}', false),
    ('10000000-0000-0000-0000-000000000005', 'op_rnf_01', '$argon2id$v=19$m=65536,t=3,p=4$2dlbQGJ5+bwwXKiJXY+x+Q$vD95L7DhgjK8bcf/FDYaYV9K9uKObrczjJ3K70lyFr4', 'RNF Shift Safety Operator 01', 'factory_operator', '{"22222222-2222-2222-2222-222222222222"}', false)
ON CONFLICT (username) DO UPDATE SET 
    display_name = EXCLUDED.display_name,
    allowed_sites = EXCLUDED.allowed_sites,
    role = EXCLUDED.role;

-- 4. Role Permissions (Least-Privilege app_runtime access for auth & session lifecycle)
GRANT SELECT, INSERT, UPDATE, DELETE ON operators, revoked_tokens TO app_runtime;
GRANT ALL ON operators, revoked_tokens TO app_migrator;

