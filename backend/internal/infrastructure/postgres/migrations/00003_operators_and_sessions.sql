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

-- Accounts are created only through local one-time bootstrap.

-- 4. Role Permissions (Least-Privilege app_runtime access for auth & session lifecycle)
GRANT SELECT, INSERT, UPDATE, DELETE ON operators, revoked_tokens TO app_runtime;
GRANT ALL ON operators, revoked_tokens TO app_migrator;

