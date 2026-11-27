-- 00020: gate counting. One counting line per camera (normalised 0..1 coordinates) and
-- in/out crossings in 5-minute buckets. Counts only: no person, track or identity is stored.
CREATE TABLE IF NOT EXISTS gate_lines (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    x1 DOUBLE PRECISION NOT NULL CHECK (x1 >= 0 AND x1 <= 1),
    y1 DOUBLE PRECISION NOT NULL CHECK (y1 >= 0 AND y1 <= 1),
    x2 DOUBLE PRECISION NOT NULL CHECK (x2 >= 0 AND x2 <= 1),
    y2 DOUBLE PRECISION NOT NULL CHECK (y2 >= 0 AND y2 <= 1),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, camera_id)
);
CREATE TABLE IF NOT EXISTS gate_counts (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    bucket TIMESTAMPTZ NOT NULL,
    in_count INTEGER NOT NULL DEFAULT 0 CHECK (in_count >= 0),
    out_count INTEGER NOT NULL DEFAULT 0 CHECK (out_count >= 0),
    PRIMARY KEY (site_id, camera_id, bucket)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['gate_lines', 'gate_counts'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE, DELETE ON gate_lines TO app_runtime;
GRANT SELECT, INSERT, UPDATE ON gate_counts TO app_runtime;
GRANT ALL ON gate_lines, gate_counts TO app_migrator;
