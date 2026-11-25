-- Allow the audit trail to record employee edits (name/department).
ALTER TABLE employee_audit DROP CONSTRAINT IF EXISTS employee_audit_action_check;
ALTER TABLE employee_audit ADD CONSTRAINT employee_audit_action_check
    CHECK (action IN ('PHOTO_ADDED', 'PHOTO_VIEWED', 'PHOTO_DELETED', 'PROFILE_VIEWED', 'EMPLOYEE_DELETED', 'EMPLOYEE_UPDATED'));
