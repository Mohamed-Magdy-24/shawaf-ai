-- 00005_violations.sql: Violations table with strict Row Level Security (RLS)
-- Governs: ORDER 5 / FINAL UI ORDER V2 (CRM-grade Analytics, Violations Workflow, and Multi-Tenant Isolation)

CREATE TABLE IF NOT EXISTS violations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    person_id VARCHAR(100), -- nullable, links to employees.employee_id or unidentified
    camera_id VARCHAR(100) NOT NULL,
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    type VARCHAR(100) NOT NULL,
    snapshot_path VARCHAR(255) NOT NULL DEFAULT '',
    status VARCHAR(50) NOT NULL DEFAULT 'NEW', -- NEW, ACKNOWLEDGED, RESOLVED, FALSE_POSITIVE
    notes TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    acknowledged_by VARCHAR(100),
    acknowledged_at TIMESTAMPTZ,
    resolved_by VARCHAR(100),
    resolved_at TIMESTAMPTZ
);

-- Enable and Force RLS per multi-tenant security architecture (ADR-011, ADR-013)
ALTER TABLE violations ENABLE ROW LEVEL SECURITY;
ALTER TABLE violations FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS violations_site_isolation_policy ON violations;
CREATE POLICY violations_site_isolation_policy ON violations
    FOR ALL
    TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);

-- Least-Privilege Grants
GRANT SELECT, INSERT, UPDATE, DELETE ON violations TO app_runtime;
GRANT ALL ON violations TO app_migrator;

-- Performance Indexes for Analytics & Dashboard Lookups
CREATE INDEX IF NOT EXISTS idx_violations_site_created ON violations (site_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_violations_person ON violations (person_id);
CREATE INDEX IF NOT EXISTS idx_violations_camera ON violations (site_id, camera_id);
CREATE INDEX IF NOT EXISTS idx_violations_status ON violations (status);
CREATE INDEX IF NOT EXISTS idx_violations_type ON violations (type);
