-- One-time account reset requested for the local deployment. Operational data
-- and audit records survive. Re-running never deletes newly bootstrapped users.
BEGIN;
ALTER TABLE cameras ALTER COLUMN rtsp_sub_url TYPE TEXT;
CREATE TABLE IF NOT EXISTS account_installation (id BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK(id), initialized BOOLEAN NOT NULL DEFAULT FALSE);
ALTER TABLE operators ADD COLUMN IF NOT EXISTS credential_version BIGINT NOT NULL DEFAULT 1;
ALTER TABLE operators ADD COLUMN IF NOT EXISTS failed_logins INTEGER NOT NULL DEFAULT 0;
ALTER TABLE operators ADD COLUMN IF NOT EXISTS locked_until TIMESTAMPTZ;
DO $$ BEGIN
 IF NOT EXISTS (SELECT 1 FROM account_installation WHERE id=TRUE) THEN
  ALTER TABLE incident_actions DROP CONSTRAINT IF EXISTS incident_actions_operator_id_fkey;
  ALTER TABLE incident_actions DROP CONSTRAINT IF EXISTS incident_actions_user_id_fkey;
  ALTER TABLE incident_actions ALTER COLUMN user_id DROP NOT NULL;
  DELETE FROM revoked_tokens;
  DELETE FROM operators;
  -- Remove obsolete user credentials without deleting historical audit rows.
  ALTER TABLE incident_actions ADD CONSTRAINT incident_actions_operator_id_fkey FOREIGN KEY(user_id) REFERENCES operators(id) ON DELETE SET NULL NOT VALID;
  DELETE FROM ws_tickets;
  ALTER TABLE audit_logs DROP CONSTRAINT IF EXISTS audit_logs_user_id_fkey;
  DELETE FROM users;
  INSERT INTO account_installation(id,initialized) VALUES(TRUE,FALSE);
 END IF;
END $$;
GRANT SELECT, UPDATE ON account_installation TO app_runtime;
CREATE UNIQUE INDEX IF NOT EXISTS operators_one_admin ON operators((role)) WHERE role='admin';
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conname='operators_local_roles') THEN
 ALTER TABLE operators ADD CONSTRAINT operators_local_roles CHECK(role IN ('admin','operator'));
END IF; END $$;
ALTER TABLE nvrs ALTER COLUMN username TYPE TEXT;
REVOKE INSERT, DELETE ON account_installation FROM app_runtime;
-- Remove historical bearer-ticket material without deleting audit history.
UPDATE audit_logs SET details_json=details_json-'ticket' WHERE action='WS_TICKET_MINTED' AND details_json ? 'ticket';
COMMIT;
