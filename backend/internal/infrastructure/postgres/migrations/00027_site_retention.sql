-- 00027: how long a site keeps violation evidence (snapshots, clips, events), set by the IT admin.
-- No row, or evidence_days = 0, means keep everything until an admin cleans it by hand.
CREATE TABLE IF NOT EXISTS site_retention (
    site_id UUID PRIMARY KEY REFERENCES sites(id) ON DELETE CASCADE,
    evidence_days INTEGER NOT NULL DEFAULT 0 CHECK (evidence_days >= 0 AND evidence_days <= 3650),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE site_retention ENABLE ROW LEVEL SECURITY;
ALTER TABLE site_retention FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS site_retention_site_isolation_policy ON site_retention;
CREATE POLICY site_retention_site_isolation_policy ON site_retention FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE ON site_retention TO app_runtime;
GRANT ALL ON site_retention TO app_migrator;
