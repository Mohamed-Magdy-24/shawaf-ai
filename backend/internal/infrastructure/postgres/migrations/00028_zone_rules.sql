-- Zone rules: who a zone is closed to, what a violation there says, and when the rule is active.
-- Days is a Monday..Sunday bitmask (bit 0 = Monday); from/to are minutes after local midnight, -1 = all day.
ALTER TABLE zones
    ADD COLUMN IF NOT EXISTS rule_mode VARCHAR(20) NOT NULL DEFAULT 'FORBIDDEN',
    ADD COLUMN IF NOT EXISTS rule_label VARCHAR(200) NOT NULL DEFAULT '',
    ADD COLUMN IF NOT EXISTS active_days SMALLINT NOT NULL DEFAULT 127,
    ADD COLUMN IF NOT EXISTS active_from_min SMALLINT NOT NULL DEFAULT -1,
    ADD COLUMN IF NOT EXISTS active_to_min SMALLINT NOT NULL DEFAULT -1;

-- A violation keeps the zone and rule as they were when it happened, so renaming or deleting a zone later does not rewrite history.
ALTER TABLE violations
    ADD COLUMN IF NOT EXISTS zone_id VARCHAR(100),
    ADD COLUMN IF NOT EXISTS zone_name VARCHAR(150),
    ADD COLUMN IF NOT EXISTS rule_text VARCHAR(400);
