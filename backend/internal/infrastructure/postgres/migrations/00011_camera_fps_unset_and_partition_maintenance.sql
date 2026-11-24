-- 00011_camera_fps_unset_and_partition_maintenance.sql
-- Forward-only and idempotent. RUNS AS THE DATABASE SUPERUSER (like 00009 and 00010): it
-- changes a table definition and creates a SECURITY DEFINER function owned by the superuser.
-- The app_runtime role cannot run this file.
--
-- 1. cameras.fps_target no longer has a built-in default of 15. A camera whose target was never
--    entered is NULL ("not set"). Existing rows keep the value they already store.
-- 2. ensure_event_partitions(n) creates the monthly events partitions for the current month
--    and the next n months. It is safe to call any number of times, from edged on start and
--    once a day, as app_runtime. Months whose rows already sit in events_default are skipped
--    (attaching over them would fail); those rows keep working.
BEGIN;

ALTER TABLE cameras ALTER COLUMN fps_target DROP NOT NULL;
ALTER TABLE cameras ALTER COLUMN fps_target DROP DEFAULT;

CREATE OR REPLACE FUNCTION ensure_event_partitions(months_ahead integer)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $fn$
DECLARE
  m date;
  nxt date;
  part text;
  clash bigint;
  created integer := 0;
BEGIN
  IF months_ahead IS NULL OR months_ahead < 1 OR months_ahead > 120 THEN
    RAISE EXCEPTION 'months_ahead must be between 1 and 120';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('ensure_event_partitions'));
  FOR i IN 0..months_ahead LOOP
    m := (date_trunc('month', now() AT TIME ZONE 'UTC') + make_interval(months => i))::date;
    nxt := (m + interval '1 month')::date;
    part := format('events_%s', to_char(m, 'YYYY_MM'));
    IF to_regclass('public.' || part) IS NOT NULL THEN CONTINUE; END IF;
    SELECT count(*) INTO clash FROM events_default
      WHERE occurred_at >= (m::text || ' 00:00:00+00')::timestamptz
        AND occurred_at <  (nxt::text || ' 00:00:00+00')::timestamptz;
    IF clash > 0 THEN CONTINUE; END IF;
    EXECUTE format('CREATE TABLE public.%I PARTITION OF public.events FOR VALUES FROM (%L) TO (%L)',
                   part, m::text || ' 00:00:00+00', nxt::text || ' 00:00:00+00');
    created := created + 1;
  END LOOP;
  RETURN created;
END
$fn$;

REVOKE ALL ON FUNCTION ensure_event_partitions(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ensure_event_partitions(integer) TO app_runtime;

SELECT ensure_event_partitions(36);

COMMIT;
