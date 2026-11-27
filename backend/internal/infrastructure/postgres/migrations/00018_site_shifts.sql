-- 00018: work shifts of a site, set by an admin. Used to report zone occupancy per shift.
-- start_minute and end_minute are minutes after local midnight; end <= start means the shift ends the next day.
CREATE TABLE IF NOT EXISTS site_shifts (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    shift_id UUID NOT NULL DEFAULT gen_random_uuid(),
    name VARCHAR(60) NOT NULL CHECK (length(btrim(name)) > 0),
    start_minute INTEGER NOT NULL CHECK (start_minute >= 0 AND start_minute < 1440),
    end_minute INTEGER NOT NULL CHECK (end_minute >= 0 AND end_minute < 1440 AND end_minute <> start_minute),
    position INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (site_id, shift_id)
);
ALTER TABLE site_shifts ENABLE ROW LEVEL SECURITY;
ALTER TABLE site_shifts FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS site_shifts_site_isolation_policy ON site_shifts;
CREATE POLICY site_shifts_site_isolation_policy ON site_shifts FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE, DELETE ON site_shifts TO app_runtime;
GRANT ALL ON site_shifts TO app_migrator;
