-- 00015_refresh_token_rotation.sql: single-use refresh tokens with reuse detection.
-- Every refresh token is one row. Using it marks it used and issues a new row in the same family.
-- A token that is presented again after it was used means it was copied: the family is deleted
-- and the operator's credential version is raised, which signs out every session of that account.
CREATE TABLE IF NOT EXISTS refresh_tokens (
    token_id   VARCHAR(64) PRIMARY KEY,
    family_id  VARCHAR(64) NOT NULL,
    operator_id UUID NOT NULL,
    used_at    TIMESTAMPTZ,
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_refresh_tokens_family ON refresh_tokens(family_id);
CREATE INDEX IF NOT EXISTS idx_refresh_tokens_exp ON refresh_tokens(expires_at);
GRANT SELECT, INSERT, UPDATE, DELETE ON refresh_tokens TO app_runtime;
GRANT ALL ON refresh_tokens TO app_migrator;
