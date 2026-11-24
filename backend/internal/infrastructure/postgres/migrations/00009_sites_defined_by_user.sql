-- 00009: sites are defined by the IT admin, not by the schema.
-- RUNS AS THE DATABASE SUPERUSER (provisioning script / docker init), not as app_runtime.
-- Migration 00001 (already applied on existing installs, so never edited) seeded two
-- factory sites and defaulted every new site code to 'BNF'. This forward migration:
--   1. removes the schema defaults so a site must always state its own code/timezone;
--   2. enforces unique site codes (case-insensitive);
--   3. removes the two seeded sites ONLY when they are provably unused (no tenant rows,
--      no user or ticket references). Installs that already hold cameras, events,
--      employees or violations on those sites keep them untouched.
-- Tenant tables are protected by FORCE row level security keyed on app.site_id, so the
-- usage check sets that context per site instead of trusting an unfiltered count.
BEGIN;
ALTER TABLE sites ALTER COLUMN code DROP DEFAULT;
ALTER TABLE sites ALTER COLUMN timezone DROP DEFAULT;
CREATE UNIQUE INDEX IF NOT EXISTS sites_code_unique ON sites ((upper(code)));

DO $$
DECLARE
  seed_id uuid;
  tenant_table text;
  used boolean;
  n bigint;
BEGIN
  FOREACH seed_id IN ARRAY ARRAY['11111111-1111-1111-1111-111111111111'::uuid, '22222222-2222-2222-2222-222222222222'::uuid] LOOP
    CONTINUE WHEN NOT EXISTS (SELECT 1 FROM sites WHERE id = seed_id);
    used := false;
    PERFORM set_config('app.site_id', seed_id::text, true);
    FOREACH tenant_table IN ARRAY ARRAY['cameras','zones','events','camera_health','incident_actions','employees','employee_embeddings','employee_presence','nvrs','violations'] LOOP
      IF to_regclass('public.' || tenant_table) IS NOT NULL THEN
        EXECUTE format('SELECT count(*) FROM %I WHERE site_id = $1', tenant_table) INTO n USING seed_id;
        IF n > 0 THEN used := true; END IF;
      END IF;
    END LOOP;
    IF EXISTS (SELECT 1 FROM users WHERE site_id = seed_id) THEN used := true; END IF;
    IF EXISTS (SELECT 1 FROM ws_tickets WHERE site_id = seed_id) THEN used := true; END IF;
    IF EXISTS (SELECT 1 FROM audit_logs WHERE site_id = seed_id) THEN used := true; END IF;
    IF to_regclass('public.outbox') IS NOT NULL THEN
      BEGIN
        EXECUTE 'SELECT count(*) FROM outbox WHERE site_id = $1' INTO n USING seed_id;
        IF n > 0 THEN used := true; END IF;
      EXCEPTION WHEN undefined_column THEN
        used := used; -- outbox has no site column on this schema
      END;
    END IF;
    IF NOT used THEN
      DELETE FROM sites WHERE id = seed_id;
    END IF;
  END LOOP;
  PERFORM set_config('app.site_id', '', true);
END $$;
COMMIT;
