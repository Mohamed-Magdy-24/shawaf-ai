-- 00004_audit_actor_type.sql: Add actor_type and actor_label to audit_logs
ALTER TABLE audit_logs ADD COLUMN IF NOT EXISTS actor_type VARCHAR(50) DEFAULT 'user';
ALTER TABLE audit_logs ADD COLUMN IF NOT EXISTS actor_label VARCHAR(100);
ALTER TABLE audit_logs DROP CONSTRAINT IF EXISTS audit_logs_user_id_fkey;
