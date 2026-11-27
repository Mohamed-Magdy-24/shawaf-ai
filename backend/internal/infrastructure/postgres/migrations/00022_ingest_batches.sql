-- 00022: retry safety for additive counters. The worker tags every heatmap or gate
-- upload with a batch id. A batch id that was already stored is acknowledged without
-- adding its counts again, so a retry after a lost reply cannot double count.
CREATE TABLE IF NOT EXISTS ingest_batches (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    batch_id VARCHAR(64) NOT NULL,
    received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, batch_id)
);
CREATE INDEX IF NOT EXISTS ingest_batches_received_idx ON ingest_batches (received_at);
ALTER TABLE ingest_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE ingest_batches FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS ingest_batches_site_isolation_policy ON ingest_batches;
CREATE POLICY ingest_batches_site_isolation_policy ON ingest_batches FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, DELETE ON ingest_batches TO app_runtime;
GRANT ALL ON ingest_batches TO app_migrator;
