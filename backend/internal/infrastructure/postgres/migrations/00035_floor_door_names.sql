-- 00035: floor door display names. The door editor collects a display name
-- for each dual-tripwire door, but floor_doors (00033) had nowhere to keep
-- it, so a name set in the UI was lost on reload and every door fell back
-- to its id. Existing rows get the empty name, which the UI already treats
-- as "show the id".
ALTER TABLE floor_doors
    ADD COLUMN IF NOT EXISTS name VARCHAR(200) NOT NULL DEFAULT '';
