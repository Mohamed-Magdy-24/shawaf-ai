-- 00032: production counting. One row per accounting window reported by the
-- counting core (ai-workers/worker/counting): raw cakes out of fryer/cooling,
-- bags out of packing, cartons sealed, and the reject stream at the raw and
-- packing stages. Re-reporting the same window replaces it, so a worker
-- retry never double-counts. Counts only: no person, track or identity.
CREATE TABLE IF NOT EXISTS production_snapshots (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    window_start TIMESTAMPTZ NOT NULL,
    window_end TIMESTAMPTZ NOT NULL CHECK (window_end > window_start),
    raw_cakes INTEGER NOT NULL CHECK (raw_cakes >= 0),
    raw_rejects INTEGER NOT NULL CHECK (raw_rejects >= 0),
    bags INTEGER NOT NULL CHECK (bags >= 0),
    packing_rejects INTEGER NOT NULL CHECK (packing_rejects >= 0),
    cartons_sealed INTEGER NOT NULL CHECK (cartons_sealed >= 0),
    sku_mix JSONB NOT NULL DEFAULT '{}',
    bags_per_carton JSONB NOT NULL DEFAULT '{}',
    reported_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, window_start, window_end)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['production_snapshots'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON production_snapshots TO app_runtime;
GRANT ALL ON production_snapshots TO app_migrator;
