-- 00041: dwell role limits (ROLE_BASED_RULES slice 6).
--
-- A dwell episode now carries the role-rule verdict beside the
-- legacy door-threshold flag: the effective limit that judged the
-- stay, whether it was exceeded, and the role/rule snapshot, so
-- reports stay truthful after roles change. Legacy rows backfill
-- over_limit from over_threshold (the pre-slice-6 meaning) and keep
-- NULL limit/role fields.
--
-- dwell_limit_min semantics are pinned here: NULL = inherit the
-- door threshold, 0 = explicitly no limit, positive = minutes.
-- Worker/Visitor seeds stay NULL (inherit); the Management seed
-- becomes 0 (no limit, spec s.2.4) — before this migration both
-- were NULL and indistinguishable.

ALTER TABLE dwell_episodes
    ADD COLUMN IF NOT EXISTS limit_sec DOUBLE PRECISION,
    ADD COLUMN IF NOT EXISTS over_limit BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS role_id UUID REFERENCES person_roles(id) ON DELETE SET NULL,
    ADD COLUMN IF NOT EXISTS role_name_snapshot TEXT NOT NULL DEFAULT '',
    ADD COLUMN IF NOT EXISTS rule_code TEXT NOT NULL DEFAULT ''
        CHECK (rule_code IN ('', 'dwell_over_limit')),
    ADD COLUMN IF NOT EXISTS rules_version TEXT NOT NULL DEFAULT '';

UPDATE dwell_episodes SET over_limit = over_threshold WHERE rule_code = '';

UPDATE person_roles
   SET dwell_limit_min = 0
 WHERE is_system AND lower(name) = 'management' AND dwell_limit_min IS NULL;
