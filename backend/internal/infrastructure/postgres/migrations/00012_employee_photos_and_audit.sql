-- 00012: sealed employee photos (biometric enrolment) and the audit trail around them.
-- Photos are stored only as AES-256-GCM ciphertext. Nothing in this table is readable without the key.

CREATE TABLE IF NOT EXISTS employee_photos (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    employee_id VARCHAR(100) NOT NULL,
    sealed BYTEA NOT NULL,
    mime_type VARCHAR(30) NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png')),
    sha256 CHAR(64) NOT NULL,
    byte_size INTEGER NOT NULL CHECK (byte_size > 0),
    quality JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_by VARCHAR(100) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT fk_employee_photos_employee FOREIGN KEY (site_id, employee_id)
        REFERENCES employees(site_id, employee_id) ON DELETE CASCADE,
    CONSTRAINT uq_employee_photo_hash UNIQUE (site_id, employee_id, sha256)
);
CREATE INDEX IF NOT EXISTS idx_employee_photos_employee ON employee_photos (site_id, employee_id, created_at);

ALTER TABLE employee_photos ENABLE ROW LEVEL SECURITY;
ALTER TABLE employee_photos FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS employee_photos_site_isolation_policy ON employee_photos;
CREATE POLICY employee_photos_site_isolation_policy ON employee_photos
    FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, DELETE ON employee_photos TO app_runtime;
GRANT ALL ON employee_photos TO app_migrator;

-- Append-only: the runtime role may add rows and read them, never change or remove them.
CREATE TABLE IF NOT EXISTS employee_audit (
    id BIGSERIAL PRIMARY KEY,
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    employee_id VARCHAR(100) NOT NULL,
    action VARCHAR(40) NOT NULL CHECK (action IN ('PHOTO_ADDED', 'PHOTO_VIEWED', 'PHOTO_DELETED', 'PROFILE_VIEWED', 'EMPLOYEE_DELETED')),
    actor VARCHAR(100) NOT NULL,
    detail VARCHAR(200) NOT NULL DEFAULT '',
    at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_employee_audit_employee ON employee_audit (site_id, employee_id, at DESC);

ALTER TABLE employee_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE employee_audit FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS employee_audit_site_isolation_policy ON employee_audit;
CREATE POLICY employee_audit_site_isolation_policy ON employee_audit
    FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT ON employee_audit TO app_runtime;
GRANT USAGE ON SEQUENCE employee_audit_id_seq TO app_runtime;
GRANT ALL ON employee_audit TO app_migrator;
