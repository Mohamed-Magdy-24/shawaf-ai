-- Local clean-start operational data only. Sites and operator logins stay intact.
BEGIN;
TRUNCATE TABLE employee_presence, employee_embeddings, employees, violations,
 incident_actions, outbox_dead_letter, outbox, events, camera_health,
 zones, cameras, nvrs, audit_logs, ws_tickets, revoked_tokens RESTART IDENTITY;
GRANT USAGE ON SCHEMA public TO app_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_runtime;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_runtime;
COMMIT;
