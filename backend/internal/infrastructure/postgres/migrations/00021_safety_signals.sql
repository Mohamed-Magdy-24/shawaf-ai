-- 00021: safety rules switches per site and the signals the cameras raise.
-- A signal is a lead for a person to confirm or dismiss. It names no worker: kind, camera, time and a short detail only.
CREATE TABLE IF NOT EXISTS safety_rules (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    rule VARCHAR(40) NOT NULL,
    enabled BOOLEAN NOT NULL DEFAULT false,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (site_id, rule)
);
CREATE TABLE IF NOT EXISTS safety_signals (
    id UUID PRIMARY KEY,
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    kind VARCHAR(40) NOT NULL,
    occurred_at TIMESTAMPTZ NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'needs_review' CHECK (status IN ('needs_review', 'confirmed', 'dismissed')),
    reviewed_at TIMESTAMPTZ,
    reviewed_by VARCHAR(100),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS safety_signals_site_time ON safety_signals (site_id, occurred_at DESC);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['safety_rules', 'safety_signals'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON safety_rules TO app_runtime;
GRANT SELECT, INSERT, UPDATE ON safety_signals TO app_runtime;
GRANT ALL ON safety_rules, safety_signals TO app_migrator;
