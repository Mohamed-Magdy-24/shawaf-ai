-- 00013: one combined incident per violation episode, followed across cameras, plus sealed face embeddings.
-- A face embedding is biometric data: stored only as AES-256-GCM ciphertext, like the photo it came from.

ALTER TABLE employee_photos ADD COLUMN IF NOT EXISTS embedding_sealed BYTEA;

CREATE TABLE IF NOT EXISTS incidents (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    employee_id VARCHAR(100),                       -- NULL until identified by a quality-gated face match
    match_score REAL,
    started_at TIMESTAMPTZ NOT NULL,
    identified_at TIMESTAMPTZ,
    ended_at TIMESTAMPTZ,
    end_reason VARCHAR(20) CHECK (end_reason IN ('identified', 'left', 'hard_cap', 'worker_stopped')),
    cameras TEXT[] NOT NULL DEFAULT '{}',           -- in the order the person was seen
    clip_path VARCHAR(255) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT fk_incident_employee FOREIGN KEY (site_id, employee_id)
        REFERENCES employees(site_id, employee_id) ON DELETE SET NULL (employee_id)
);
CREATE INDEX IF NOT EXISTS idx_incidents_site_time ON incidents (site_id, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_incidents_employee ON incidents (site_id, employee_id, started_at DESC);

-- Where the person was seen during the incident: one row per camera hop, for the journey view.
CREATE TABLE IF NOT EXISTS incident_sightings (
    id BIGSERIAL PRIMARY KEY,
    incident_id UUID NOT NULL REFERENCES incidents(id) ON DELETE CASCADE,
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL,
    first_seen TIMESTAMPTZ NOT NULL,
    last_seen TIMESTAMPTZ NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_incident_sightings_incident ON incident_sightings (incident_id, first_seen);

ALTER TABLE violations ADD COLUMN IF NOT EXISTS incident_id UUID REFERENCES incidents(id) ON DELETE SET NULL;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['incidents', 'incident_sightings'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
      USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
      WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
    EXECUTE format('GRANT ALL ON %I TO app_migrator', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON incidents TO app_runtime;
GRANT SELECT, INSERT ON incident_sightings TO app_runtime;
GRANT USAGE ON SEQUENCE incident_sightings_id_seq TO app_runtime;
GRANT UPDATE (embedding_sealed) ON employee_photos TO app_runtime;

-- Admin-controlled switches. Both default OFF; a missing row means OFF.
-- While face_matching is off no gallery is loaded and no identity is computed.
CREATE TABLE IF NOT EXISTS site_identity_settings (
    site_id UUID PRIMARY KEY REFERENCES sites(id) ON DELETE CASCADE,
    face_matching BOOLEAN NOT NULL DEFAULT FALSE,
    cross_camera_linking BOOLEAN NOT NULL DEFAULT FALSE,
    updated_by VARCHAR(100) NOT NULL DEFAULT '',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
ALTER TABLE site_identity_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE site_identity_settings FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS site_identity_settings_site_isolation_policy ON site_identity_settings;
CREATE POLICY site_identity_settings_site_isolation_policy ON site_identity_settings
    FOR ALL TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);
GRANT SELECT, INSERT, UPDATE ON site_identity_settings TO app_runtime;
GRANT ALL ON site_identity_settings TO app_migrator;
