-- 00010_indexes_and_partitions.sql
-- RUNS AS THE DATABASE SUPERUSER (provisioning script / docker init), not as app_runtime.
-- Forward-only and idempotent. Adds indexes for queries that already exist in the code
-- (incident history by event, audit trail by time, ticket and dead-letter cleanup) and
-- creates the monthly event partitions for the next 24 months so rows never pile up in
-- events_default. A month is skipped when events_default already holds rows for it
-- (attaching a partition over existing default rows would fail); those rows keep working.
BEGIN;

CREATE INDEX IF NOT EXISTS idx_incident_actions_event ON incident_actions (site_id, event_id, action_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_created ON audit_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_site_created ON audit_logs (site_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_ws_tickets_expires ON ws_tickets (expires_at);
CREATE INDEX IF NOT EXISTS idx_outbox_dead_letter_site ON outbox_dead_letter (site_id, failed_at DESC);
CREATE INDEX IF NOT EXISTS idx_outbox_sent_cleanup ON outbox (created_at) WHERE status = 'SENT';

DO $$
DECLARE
  m date;
  nxt date;
  part text;
  clash bigint;
BEGIN
  FOR i IN 0..23 LOOP
    m := (date_trunc('month', now() AT TIME ZONE 'UTC') + make_interval(months => i))::date;
    nxt := (m + interval '1 month')::date;
    part := format('events_%s', to_char(m, 'YYYY_MM'));
    IF to_regclass('public.' || part) IS NOT NULL THEN CONTINUE; END IF;
    SELECT count(*) INTO clash FROM events_default
      WHERE occurred_at >= m::timestamptz AND occurred_at < nxt::timestamptz;
    IF clash > 0 THEN CONTINUE; END IF;
    EXECUTE format('CREATE TABLE %I PARTITION OF events FOR VALUES FROM (%L) TO (%L)',
                   part, m::text || ' 00:00:00+00', nxt::text || ' 00:00:00+00');
  END LOOP;
END $$;

COMMIT;
