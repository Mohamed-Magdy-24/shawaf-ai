-- Operator sessions authenticate against operators, not the retired users table.
-- Existing incident rows are retained; new rows require a real operator.
ALTER TABLE incident_actions DROP CONSTRAINT IF EXISTS incident_actions_user_id_fkey;
ALTER TABLE incident_actions DROP CONSTRAINT IF EXISTS incident_actions_operator_id_fkey;
ALTER TABLE incident_actions ADD CONSTRAINT incident_actions_operator_id_fkey
 FOREIGN KEY (user_id) REFERENCES operators(id) NOT VALID;
