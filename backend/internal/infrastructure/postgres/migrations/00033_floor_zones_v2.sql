-- 00033: Zone Engine v2 storage. Floor-map zones (polygons in floor metres,
-- with schedules and hysteresis/dwell settings), dual-tripwire doors, and
-- per-camera homography calibrations (image pixel <-> floor correspondences).
-- These mirror ai-workers/worker/zones_v2 dataclasses field for field; the
-- legacy image-space camera zones are untouched.
CREATE TABLE IF NOT EXISTS floor_zones (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    zone_id VARCHAR(100) NOT NULL,
    type VARCHAR(32) NOT NULL,
    name VARCHAR(200) NOT NULL DEFAULT '',
    polygon JSONB NOT NULL,
    schedule JSONB NOT NULL DEFAULT '[]',
    hysteresis_m DOUBLE PRECISION NOT NULL DEFAULT 0.3 CHECK (hysteresis_m >= 0),
    min_dwell_sec DOUBLE PRECISION NOT NULL DEFAULT 2.0 CHECK (min_dwell_sec >= 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, zone_id)
);
CREATE TABLE IF NOT EXISTS floor_doors (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    door_id VARCHAR(100) NOT NULL,
    outer_line JSONB NOT NULL,
    inner_line JSONB NOT NULL,
    inside_point JSONB NOT NULL,
    loiter_sec DOUBLE PRECISION NOT NULL DEFAULT 10 CHECK (loiter_sec >= 0),
    tailgate_window_sec DOUBLE PRECISION NOT NULL DEFAULT 1.5 CHECK (tailgate_window_sec >= 0),
    badge_controlled BOOLEAN NOT NULL DEFAULT false,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, door_id)
);
CREATE TABLE IF NOT EXISTS camera_calibrations (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    correspondences JSONB NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, camera_id)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['floor_zones', 'floor_doors', 'camera_calibrations'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE, DELETE ON floor_zones, floor_doors, camera_calibrations TO app_runtime;
GRANT ALL ON floor_zones, floor_doors, camera_calibrations TO app_migrator;
