-- 00024: one drawn area per camera and purpose, as a polygon in 0..1 picture coordinates.
-- Today the only purpose is keep_clear: a walkway or exit that must stay free of standing people.
CREATE TABLE IF NOT EXISTS camera_areas (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    kind VARCHAR(32) NOT NULL CHECK (kind IN ('keep_clear')),
    points JSONB NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, camera_id, kind)
);
ALTER TABLE camera_areas ENABLE ROW LEVEL SECURITY;
ALTER TABLE camera_areas FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS camera_areas_site_isolation_policy ON camera_areas;
CREATE POLICY camera_areas_site_isolation_policy ON camera_areas FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE, DELETE ON camera_areas TO app_runtime;
GRANT ALL ON camera_areas TO app_migrator;
