-- The head crop that matched a person is kept only as AES-GCM ciphertext (sealed by the application).
ALTER TABLE incidents ADD COLUMN IF NOT EXISTS identity_photo_sealed BYTEA;

-- Matching and recording times for one violation episode, set per site in Settings.
-- reid_window_sec: how long after leaving a camera a person can still be matched on another camera.
-- track_hold_ms: how long a person can vanish on one camera (occlusion) and keep the same id.
-- id_tail_sec: recording continues this long AFTER the person is identified, then stops.
-- incident_cap_sec: recording stops after this long even if nobody was identified (the violation stays Unknown).
ALTER TABLE site_identity_settings
    ADD COLUMN IF NOT EXISTS reid_window_sec INTEGER NOT NULL DEFAULT 600,
    ADD COLUMN IF NOT EXISTS track_hold_ms INTEGER NOT NULL DEFAULT 1500,
    ADD COLUMN IF NOT EXISTS id_tail_sec INTEGER NOT NULL DEFAULT 10,
    ADD COLUMN IF NOT EXISTS incident_cap_sec INTEGER NOT NULL DEFAULT 3600;
ALTER TABLE site_identity_settings DROP CONSTRAINT IF EXISTS site_identity_settings_reid_window_chk;
ALTER TABLE site_identity_settings ADD CONSTRAINT site_identity_settings_reid_window_chk CHECK (reid_window_sec BETWEEN 30 AND 86400);
ALTER TABLE site_identity_settings DROP CONSTRAINT IF EXISTS site_identity_settings_track_hold_chk;
ALTER TABLE site_identity_settings ADD CONSTRAINT site_identity_settings_track_hold_chk CHECK (track_hold_ms BETWEEN 500 AND 10000);
ALTER TABLE site_identity_settings DROP CONSTRAINT IF EXISTS site_identity_settings_id_tail_chk;
ALTER TABLE site_identity_settings ADD CONSTRAINT site_identity_settings_id_tail_chk CHECK (id_tail_sec BETWEEN 1 AND 300);
ALTER TABLE site_identity_settings DROP CONSTRAINT IF EXISTS site_identity_settings_incident_cap_chk;
ALTER TABLE site_identity_settings ADD CONSTRAINT site_identity_settings_incident_cap_chk CHECK (incident_cap_sec BETWEEN 30 AND 21600);
