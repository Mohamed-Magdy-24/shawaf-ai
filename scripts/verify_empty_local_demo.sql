-- Fails at the database, not merely at the presentation layer, if anything remains.
DO $$
DECLARE t text; n bigint;
BEGIN
 FOREACH t IN ARRAY ARRAY['employees','employee_embeddings','employee_presence',
 'violations','events','incident_actions','outbox','outbox_dead_letter',
 'camera_health','zones','cameras','nvrs','audit_logs','ws_tickets','revoked_tokens']
 LOOP
  EXECUTE format('SELECT count(*) FROM %I',t) INTO n;
  RAISE NOTICE '% = %',t,n;
  IF n <> 0 THEN RAISE EXCEPTION 'Reset verification failed: % has % rows',t,n; END IF;
 END LOOP;
END $$;
SELECT 'preserved_sites' AS configuration, count(*) AS rows FROM sites
UNION ALL SELECT 'preserved_operator_logins',count(*) FROM operators;
