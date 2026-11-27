-- 00017: how long each zone was occupied. One row per occupied interval, reported by the worker.
-- Zone level only: it holds counts and seconds, never who was in the zone. No history is dropped when a zone is redrawn,
-- so there is no foreign key to zones; the zone's name is kept as it was when the interval was recorded.
CREATE TABLE IF NOT EXISTS zone_occupancy (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    interval_id UUID NOT NULL,
    camera_id VARCHAR(100) NOT NULL,
    zone_id VARCHAR(100) NOT NULL,
    zone_name VARCHAR(150) NOT NULL DEFAULT '',
    started_at TIMESTAMPTZ NOT NULL,
    ended_at TIMESTAMPTZ NOT NULL,
    peak_people INTEGER NOT NULL DEFAULT 0 CHECK (peak_people >= 0),
    person_seconds DOUBLE PRECISION NOT NULL DEFAULT 0 CHECK (person_seconds >= 0),
    visits INTEGER NOT NULL DEFAULT 0 CHECK (visits >= 0),
    closed BOOLEAN NOT NULL DEFAULT FALSE,
    PRIMARY KEY (site_id, interval_id)
);
CREATE INDEX IF NOT EXISTS idx_zone_occupancy_site_time ON zone_occupancy (site_id, started_at DESC);

ALTER TABLE zone_occupancy ENABLE ROW LEVEL SECURITY;
ALTER TABLE zone_occupancy FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS zone_occupancy_site_isolation_policy ON zone_occupancy;
CREATE POLICY zone_occupancy_site_isolation_policy ON zone_occupancy FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE ON zone_occupancy TO app_runtime;
GRANT ALL ON zone_occupancy TO app_migrator;
