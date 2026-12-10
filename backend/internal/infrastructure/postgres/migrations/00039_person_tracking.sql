-- 00039: designated-person tracking — designations and sightings.
-- The durable middle of the tracking loop (spec:
-- PERSON_IDENTITY_AND_REPORTS, designated-person tracking): an
-- operator designates one identity per site — an enrolled registry
-- person (person_id, the registry UUID the swarm envelope carries) or
-- one anonymous appearance cluster (global_id) — and the backend
-- holds that instruction so the site's edge coordinator can pick it
-- up over the worker channel and survive restarts; the coordinator's
-- sightings of the identity are posted back here, and the operator's
-- track view reads its current position and trail from these tables.
-- A designation is time-boxed (expires_at) and at most one per site
-- is in force (the partial unique index below): starting a new one
-- ends the old. Tracking is operator-initiated and every start/stop
-- is audit-logged by the handlers; no face material is stored here —
-- identity is by registry id or anonymous cluster reference only.
CREATE TABLE IF NOT EXISTS person_track_designations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    person_id UUID REFERENCES persons(id) ON DELETE CASCADE,
    global_id VARCHAR(200),
    designated_by VARCHAR(100) NOT NULL DEFAULT '',
    designated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ,
    ended_at TIMESTAMPTZ,
    end_reason VARCHAR(20)
        CHECK (end_reason IS NULL OR end_reason IN ('operator', 'superseded', 'expired')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK ((person_id IS NOT NULL) <> (global_id IS NOT NULL)),
    CHECK (expires_at IS NULL OR expires_at > designated_at),
    CHECK (ended_at IS NULL OR ended_at >= designated_at),
    CHECK ((ended_at IS NULL) = (end_reason IS NULL))
);
-- One designation in force per site: the coordinator follows a
-- single identity, and a second live row would make the edge relay
-- ambiguous. Ended rows do not participate.
CREATE UNIQUE INDEX IF NOT EXISTS uq_person_track_designations_one_live
    ON person_track_designations (site_id) WHERE ended_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_person_track_designations_person
    ON person_track_designations (site_id, person_id, designated_at DESC);
CREATE INDEX IF NOT EXISTS idx_person_track_designations_cluster
    ON person_track_designations (site_id, global_id, designated_at DESC);
CREATE TABLE IF NOT EXISTS person_track_sightings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    designation_id UUID NOT NULL REFERENCES person_track_designations(id) ON DELETE CASCADE,
    global_id VARCHAR(200) NOT NULL DEFAULT '',
    camera_id VARCHAR(100) NOT NULL,
    observed_at TIMESTAMPTZ NOT NULL,
    floor_x DOUBLE PRECISION,
    floor_y DOUBLE PRECISION,
    ptz_capable BOOLEAN NOT NULL DEFAULT false,
    person_id UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_person_track_sighting UNIQUE (designation_id, camera_id, observed_at)
);
CREATE INDEX IF NOT EXISTS idx_person_track_sightings_trail
    ON person_track_sightings (site_id, designation_id, observed_at);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['person_track_designations', 'person_track_sightings'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
-- UPDATE on designations exists for one purpose: ending a designation
-- (operator stop, supersede, and the stored end of an expired row).
-- Sightings are append-only.
GRANT SELECT, INSERT, UPDATE ON person_track_designations TO app_runtime;
GRANT ALL ON person_track_designations TO app_migrator;
GRANT SELECT, INSERT ON person_track_sightings TO app_runtime;
GRANT ALL ON person_track_sightings TO app_migrator;
