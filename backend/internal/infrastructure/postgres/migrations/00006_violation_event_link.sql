-- Retain the exact partitioned event key, including non-UUID worker IDs.
ALTER TABLE violations ADD COLUMN IF NOT EXISTS event_id VARCHAR(64);
ALTER TABLE violations ADD COLUMN IF NOT EXISTS event_occurred_at TIMESTAMPTZ;
-- Recover old worker records only where the match is unambiguous.
WITH matches AS (
 SELECT v.id, e.event_id, e.occurred_at,
        count(*) OVER (PARTITION BY v.id) AS candidates
 FROM violations v JOIN events e ON e.site_id = v.site_id
  AND e.camera_id = v.camera_id AND e.event_type = v.type
  AND e.occurred_at = v.created_at
 WHERE v.event_id IS NULL
)
UPDATE violations v SET event_id = m.event_id, event_occurred_at = m.occurred_at
FROM matches m WHERE v.id = m.id AND m.candidates = 1;
CREATE INDEX IF NOT EXISTS idx_violations_event_key
 ON violations (site_id, event_id, event_occurred_at);
