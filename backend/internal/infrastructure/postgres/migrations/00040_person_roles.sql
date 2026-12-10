-- 00040: role-based rules, unknown-person alerts and visits (spec:
-- ROLE_BASED_RULES, owner directive 2026-12-10). A role is operator-defined
-- data per site — Worker (denied by default: a worker goes only where he is
-- allowed), Management (not restricted) and Visitor are seeded rows the
-- operator can rename and re-rule; nothing about them is hardcoded in
-- evaluation. role_zone_rules is the matrix: one cell per (role, zone) or
-- (role, zone type), every dimension tri-state (NULL = inherit). There is
-- deliberately no Unknown role: an unidentified person is an alert state
-- (unknown_alerts) the operator resolves by enrolling them or marking a
-- visit — never a violation, per the owner's explicit rule. visits holds
-- a temporary, sealed face embedding that auto-expires with the visit
-- window; no visitor biometric outlives it. site_role_settings carries the
-- rollout mode (off/shadow/enforce, seeded off — enforcement ships dark)
-- and the unknown-alert severity overrides. violations gains the rule
-- snapshot columns so reports stay truthful after roles change; the
-- existing zone_id/zone_name columns (ingestion) are the zone snapshot and
-- are reused, not duplicated. role_shadow_counters stores only aggregate
-- shadow-mode counts — shadow must never become a shadow violation store.
CREATE TABLE IF NOT EXISTS person_roles (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    name VARCHAR(100) NOT NULL,
    description VARCHAR(500) NOT NULL DEFAULT '',
    is_system BOOLEAN NOT NULL DEFAULT false,
    default_access VARCHAR(10) NOT NULL DEFAULT 'denied'
        CHECK (default_access IN ('allowed', 'denied')),
    default_mask_required BOOLEAN NOT NULL DEFAULT true,
    default_hairnet_required BOOLEAN NOT NULL DEFAULT true,
    dwell_limit_min INTEGER CHECK (dwell_limit_min IS NULL OR dwell_limit_min > 0),
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Role names are unique per site, case-insensitively: "Worker" and
-- "worker" as two roles would make every rule conversation ambiguous.
CREATE UNIQUE INDEX IF NOT EXISTS uq_person_roles_site_name
    ON person_roles (site_id, lower(name));
CREATE INDEX IF NOT EXISTS idx_person_roles_site_sort
    ON person_roles (site_id, sort_order, name);
CREATE TABLE IF NOT EXISTS role_zone_rules (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    role_id UUID NOT NULL REFERENCES person_roles(id) ON DELETE CASCADE,
    zone_id VARCHAR(100),
    zone_type VARCHAR(32),
    access VARCHAR(10) CHECK (access IS NULL OR access IN ('allowed', 'denied')),
    mask_required BOOLEAN,
    hairnet_required BOOLEAN,
    dwell_limit_min INTEGER CHECK (dwell_limit_min IS NULL OR dwell_limit_min > 0),
    schedule JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK ((zone_id IS NOT NULL) <> (zone_type IS NOT NULL)),
    CHECK (zone_type IS NULL OR zone_type IN ('smoking_allowed', 'smoking_forbidden',
        'restricted_entry', 'ppe_required', 'vehicle_only', 'pedestrian_walkway',
        'loitering_watch'))
);
-- One matrix cell per (role, zone) and per (role, zone type).
CREATE UNIQUE INDEX IF NOT EXISTS uq_role_zone_rules_zone
    ON role_zone_rules (role_id, zone_id) WHERE zone_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_role_zone_rules_type
    ON role_zone_rules (role_id, zone_type) WHERE zone_type IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_role_zone_rules_site_role
    ON role_zone_rules (site_id, role_id);
CREATE TABLE IF NOT EXISTS site_role_settings (
    site_id UUID PRIMARY KEY REFERENCES sites(id) ON DELETE CASCADE,
    mode VARCHAR(10) NOT NULL DEFAULT 'off'
        CHECK (mode IN ('off', 'shadow', 'enforce')),
    visitor_role_id UUID REFERENCES person_roles(id) ON DELETE SET NULL,
    severity_by_zone_type JSONB,
    updated_by VARCHAR(100) NOT NULL DEFAULT '',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS unknown_alerts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    episode_key VARCHAR(200) NOT NULL,
    zone_id VARCHAR(100),
    zone_name VARCHAR(200) NOT NULL DEFAULT '',
    zone_type VARCHAR(32) NOT NULL DEFAULT '',
    camera_id VARCHAR(100) NOT NULL DEFAULT '',
    camera_name VARCHAR(200) NOT NULL DEFAULT '',
    severity VARCHAR(10) NOT NULL DEFAULT 'routine'
        CHECK (severity IN ('routine', 'elevated', 'critical')),
    identity_status VARCHAR(20) NOT NULL
        CHECK (identity_status IN ('not_enrolled', 'not_identifiable')),
    ppe_observations JSONB NOT NULL DEFAULT '{}',
    snapshot_path VARCHAR(500) NOT NULL DEFAULT '',
    clip_path VARCHAR(500) NOT NULL DEFAULT '',
    -- Sealed temporary embedding the worker computed for this unknown, when
    -- the face was usable. It exists so mark-as-visit can recognise the
    -- visitor during the window without the backend ever holding a face
    -- model; it is transferred to the visit on resolution and cleared
    -- here, and cleared on dismiss/enroll. Same sealing discipline as
    -- persons.face_embedding_enc.
    embedding_enc TEXT,
    first_seen_at TIMESTAMPTZ NOT NULL,
    last_seen_at TIMESTAMPTZ NOT NULL,
    sighting_count INTEGER NOT NULL DEFAULT 1 CHECK (sighting_count > 0),
    status VARCHAR(20) NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'enrolled', 'visit', 'dismissed', 'auto_cancelled')),
    resolved_person_id UUID REFERENCES persons(id) ON DELETE SET NULL,
    resolved_visit_id UUID,
    dismiss_reason VARCHAR(500),
    resolved_by VARCHAR(100),
    resolved_at TIMESTAMPTZ,
    rules_version VARCHAR(128) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_unknown_alerts_site_episode UNIQUE (site_id, episode_key),
    CHECK (last_seen_at >= first_seen_at)
);
CREATE INDEX IF NOT EXISTS idx_unknown_alerts_queue
    ON unknown_alerts (site_id, status, severity, first_seen_at DESC);
CREATE TABLE IF NOT EXISTS visits (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    visitor_name VARCHAR(200) NOT NULL DEFAULT '',
    host_person_id UUID REFERENCES persons(id) ON DELETE SET NULL,
    host_name VARCHAR(200) NOT NULL DEFAULT '',
    purpose VARCHAR(500) NOT NULL DEFAULT '',
    valid_from TIMESTAMPTZ NOT NULL,
    valid_until TIMESTAMPTZ NOT NULL,
    allowed_zone_ids JSONB,
    status VARCHAR(10) NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'ended', 'expired')),
    embedding_enc TEXT,
    embedding_expires_at TIMESTAMPTZ,
    origin_alert_id UUID REFERENCES unknown_alerts(id) ON DELETE SET NULL,
    created_by VARCHAR(100) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (valid_until > valid_from)
);
CREATE INDEX IF NOT EXISTS idx_visits_site_status
    ON visits (site_id, status, valid_until);
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_unknown_alerts_visit') THEN
    ALTER TABLE unknown_alerts
        ADD CONSTRAINT fk_unknown_alerts_visit FOREIGN KEY (resolved_visit_id)
        REFERENCES visits(id) ON DELETE SET NULL;
  END IF;
END $$;
-- Aggregate shadow-mode counters only: counts per hour bucket, rule, role,
-- identity status and severity. No snapshots, no person references — the
-- preview must never become a shadow violation or alert store.
CREATE TABLE IF NOT EXISTS role_shadow_counters (
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    bucket_hour TIMESTAMPTZ NOT NULL,
    outcome VARCHAR(20) NOT NULL
        CHECK (outcome IN ('would_violate', 'suppressed', 'unknown_alert')),
    rule_code VARCHAR(40) NOT NULL DEFAULT '',
    role_name VARCHAR(100) NOT NULL DEFAULT '',
    identity_status VARCHAR(20) NOT NULL DEFAULT '',
    severity VARCHAR(10) NOT NULL DEFAULT '',
    count BIGINT NOT NULL DEFAULT 0 CHECK (count >= 0),
    PRIMARY KEY (site_id, bucket_hour, outcome, rule_code, role_name, identity_status, severity)
);
-- Every enrolled person carries exactly one role. The column lands
-- nullable, is backfilled to the site's seeded Worker role below (the
-- restrictive default; enforcement ships dark so the operator reassigns
-- management before enforce), then becomes NOT NULL.
ALTER TABLE persons ADD COLUMN IF NOT EXISTS role_id UUID REFERENCES person_roles(id);
-- Violation rule snapshot (spec 3.4). All nullable: legacy rows and
-- legacy-path events carry none of it. zone_id/zone_name already exist
-- from ingestion and serve as the zone snapshot.
ALTER TABLE violations
    ADD COLUMN IF NOT EXISTS role_id UUID,
    ADD COLUMN IF NOT EXISTS role_name_snapshot VARCHAR(100),
    ADD COLUMN IF NOT EXISTS rule_code VARCHAR(40)
        CHECK (rule_code IS NULL OR rule_code IN ('zone_access_denied', 'ppe_mask_missing',
            'ppe_hairnet_missing', 'dwell_over_limit')),
    ADD COLUMN IF NOT EXISTS identity_status VARCHAR(20)
        CHECK (identity_status IS NULL OR identity_status IN ('identified', 'not_enrolled',
            'not_identifiable')),
    ADD COLUMN IF NOT EXISTS visit_id UUID,
    ADD COLUMN IF NOT EXISTS rules_version VARCHAR(128);
-- Seed the three roles and the settings row for every existing site.
-- Worker: denied by default, mask + hairnet where the place requires.
-- Management: allowed, no PPE, no dwell limit. Visitor follows Worker.
-- Site creation seeds the same rows (sites repo); the store also ensures
-- them lazily so a site created by any other path is never role-less.
INSERT INTO person_roles (site_id, name, description, is_system, default_access,
        default_mask_required, default_hairnet_required, dwell_limit_min, sort_order)
SELECT s.id, seed.name, seed.description, seed.is_system, seed.default_access,
        seed.mask_required, seed.hairnet_required, seed.dwell_limit_min, seed.sort_order
FROM sites s
CROSS JOIN (VALUES
    ('Worker', 'Restricted to assigned places; PPE where the place requires it.', true, 'denied', true, true, NULL::integer, 0),
    ('Management', 'Not restricted by place; no PPE requirement by default.', true, 'allowed', false, false, NULL::integer, 1),
    ('Visitor', 'Applied during a marked visit window.', false, 'denied', true, true, NULL::integer, 2)
) AS seed(name, description, is_system, default_access, mask_required, hairnet_required, dwell_limit_min, sort_order)
ON CONFLICT DO NOTHING;
INSERT INTO site_role_settings (site_id, mode, visitor_role_id)
SELECT s.id, 'off', (SELECT r.id FROM person_roles r WHERE r.site_id = s.id AND lower(r.name) = 'visitor')
FROM sites s
ON CONFLICT (site_id) DO NOTHING;
UPDATE persons p SET role_id = (
    SELECT r.id FROM person_roles r WHERE r.site_id = p.site_id
    ORDER BY (lower(r.name) = 'worker') DESC, r.is_system DESC, r.sort_order, r.name
    LIMIT 1)
WHERE p.role_id IS NULL;
ALTER TABLE persons ALTER COLUMN role_id SET NOT NULL;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['person_roles', 'role_zone_rules', 'site_role_settings',
      'unknown_alerts', 'visits', 'role_shadow_counters'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE, DELETE ON person_roles, role_zone_rules, site_role_settings, unknown_alerts, visits TO app_runtime;
GRANT ALL ON person_roles, role_zone_rules, site_role_settings, unknown_alerts, visits TO app_migrator;
GRANT SELECT, INSERT, UPDATE ON role_shadow_counters TO app_runtime;
GRANT ALL ON role_shadow_counters TO app_migrator;
