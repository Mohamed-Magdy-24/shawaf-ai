-- 00037: floor door kinds and dwell settings. A door gains a kind —
-- 'entrance' (the pre-existing behaviour, and the default for every door
-- saved before this migration), 'restricted', or 'dwell'. A dwell door
-- (the bathroom door is the case this exists for) opens a dwell episode
-- on entry and closes it on exit (dwell_episodes, 00036); its threshold
-- is the stay length in minutes beyond which the stay is flagged, and
-- dwell_alert_inbox opts that flag into the alerts inbox instead of
-- leaving it report-only. The dwell columns stay NULL/false on non-dwell
-- doors: the handlers clear them there, so a door's kind alone decides
-- whether they mean anything.
ALTER TABLE floor_doors
    ADD COLUMN IF NOT EXISTS kind VARCHAR(32) NOT NULL DEFAULT 'entrance'
        CHECK (kind IN ('entrance', 'restricted', 'dwell')),
    ADD COLUMN IF NOT EXISTS dwell_threshold_min INTEGER
        CHECK (dwell_threshold_min IS NULL OR dwell_threshold_min > 0),
    ADD COLUMN IF NOT EXISTS dwell_alert_inbox BOOLEAN NOT NULL DEFAULT false;
