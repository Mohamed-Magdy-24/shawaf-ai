-- 00023: camera uptime history. One row per camera and 5-minute bucket in which at least
-- one heartbeat arrived while the camera was online. Uptime is the share of buckets with a
-- heartbeat, counted from the first heartbeat on record. Counts only, no pictures.
CREATE TABLE IF NOT EXISTS camera_heartbeats (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    bucket TIMESTAMPTZ NOT NULL,
    beats INTEGER NOT NULL DEFAULT 1 CHECK (beats >= 1),
    PRIMARY KEY (site_id, camera_id, bucket)
);
ALTER TABLE camera_heartbeats ENABLE ROW LEVEL SECURITY;
ALTER TABLE camera_heartbeats FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS camera_heartbeats_site_isolation_policy ON camera_heartbeats;
CREATE POLICY camera_heartbeats_site_isolation_policy ON camera_heartbeats FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE ON camera_heartbeats TO app_runtime;
GRANT ALL ON camera_heartbeats TO app_migrator;
