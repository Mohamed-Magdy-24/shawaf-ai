-- 00036: governed person registry, violation attribution and door dwell.
-- persons is the operator-enrolled registry behind person identification:
-- a person exists here only when an operator enrolled them by hand with
-- their own business id, name and photo (no bulk harvesting, no matching
-- against anyone outside this table). Face embeddings are stored only as
-- AES-256-GCM ciphertext (face_embedding_enc, sealed by the backend crypto
-- helper with the deployment encryption key) and never leave the backend
-- in plaintext. Person photos follow the employee_photos discipline of
-- 00012: sealed bytes in person_photos, opened only through the vault.
-- violations gains the attribution record (who, how sure, by what source);
-- violations.person_id itself predates this migration (00005) and keeps
-- its meaning: the person's business id within the site, or NULL while the
-- person is unknown. dwell_episodes is the door-only bathroom/dwell record:
-- an entry/exit pair per episode, attributed to the enrolled person when
-- known, otherwise to the anonymous appearance cluster that produced it.
CREATE TABLE IF NOT EXISTS persons (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    business_id VARCHAR(100) NOT NULL,
    full_name VARCHAR(200) NOT NULL,
    photo_evidence_id UUID,
    face_embedding_enc TEXT,
    enrolled_by VARCHAR(100) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_persons_site_business UNIQUE (site_id, business_id)
);
CREATE INDEX IF NOT EXISTS idx_persons_site_name ON persons (site_id, full_name);
CREATE TABLE IF NOT EXISTS person_photos (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    person_id UUID NOT NULL REFERENCES persons(id) ON DELETE CASCADE,
    sealed BYTEA NOT NULL,
    mime_type VARCHAR(30) NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png')),
    sha256 CHAR(64) NOT NULL,
    byte_size INTEGER NOT NULL CHECK (byte_size > 0),
    created_by VARCHAR(100) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_person_photo_hash UNIQUE (site_id, person_id, sha256)
);
CREATE INDEX IF NOT EXISTS idx_person_photos_person ON person_photos (site_id, person_id, created_at);
ALTER TABLE persons
    ADD CONSTRAINT fk_persons_photo FOREIGN KEY (photo_evidence_id)
    REFERENCES person_photos(id) ON DELETE SET NULL;
ALTER TABLE violations
    ADD COLUMN IF NOT EXISTS person_match_confidence DOUBLE PRECISION
        CHECK (person_match_confidence IS NULL OR (person_match_confidence >= 0 AND person_match_confidence <= 1)),
    ADD COLUMN IF NOT EXISTS person_match_source VARCHAR(20)
        CHECK (person_match_source IS NULL OR person_match_source IN ('auto', 'manual'));
CREATE TABLE IF NOT EXISTS dwell_episodes (
    id UUID PRIMARY KEY,
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    door_id VARCHAR(100) NOT NULL,
    person_id VARCHAR(100),
    cluster_ref VARCHAR(200),
    entered_at TIMESTAMPTZ NOT NULL,
    exited_at TIMESTAMPTZ NOT NULL,
    duration_sec INTEGER NOT NULL CHECK (duration_sec >= 0),
    over_threshold BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (exited_at >= entered_at),
    CHECK (person_id IS NOT NULL OR cluster_ref IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS idx_dwell_episodes_site_entered ON dwell_episodes (site_id, entered_at);
CREATE INDEX IF NOT EXISTS idx_dwell_episodes_site_person ON dwell_episodes (site_id, person_id, entered_at);
CREATE INDEX IF NOT EXISTS idx_dwell_episodes_site_cluster ON dwell_episodes (site_id, cluster_ref, entered_at);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['persons', 'person_photos', 'dwell_episodes'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE, DELETE ON persons TO app_runtime;
GRANT ALL ON persons TO app_migrator;
GRANT SELECT, INSERT, DELETE ON person_photos TO app_runtime;
GRANT ALL ON person_photos TO app_migrator;
-- UPDATE is granted for one purpose: attributing an anonymous cluster's
-- episodes to a person when that cluster is enrolled (history follows the
-- person). Rows are otherwise append-only.
GRANT SELECT, INSERT, UPDATE ON dwell_episodes TO app_runtime;
GRANT ALL ON dwell_episodes TO app_migrator;
