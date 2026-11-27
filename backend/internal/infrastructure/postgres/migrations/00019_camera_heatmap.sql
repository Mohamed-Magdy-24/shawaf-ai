-- 00019: where people stood in each camera's picture, as hourly counts per grid cell (32 x 18).
-- Places only: no person, track or identity is stored.
CREATE TABLE IF NOT EXISTS camera_heat (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    bucket TIMESTAMPTZ NOT NULL,
    gx SMALLINT NOT NULL CHECK (gx >= 0 AND gx < 32),
    gy SMALLINT NOT NULL CHECK (gy >= 0 AND gy < 18),
    hits BIGINT NOT NULL CHECK (hits >= 0),
    PRIMARY KEY (site_id, camera_id, bucket, gx, gy)
);
ALTER TABLE camera_heat ENABLE ROW LEVEL SECURITY;
ALTER TABLE camera_heat FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS camera_heat_site_isolation_policy ON camera_heat;
CREATE POLICY camera_heat_site_isolation_policy ON camera_heat FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE ON camera_heat TO app_runtime;
GRANT ALL ON camera_heat TO app_migrator;
