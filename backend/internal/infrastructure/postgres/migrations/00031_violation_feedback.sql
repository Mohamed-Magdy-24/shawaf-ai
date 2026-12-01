-- 00031_violation_feedback.sql: an operator's verdict on one alarm ("correct" or "wrong").
-- It is kept apart from the workflow status so a supervisor can acknowledge or resolve an alarm and
-- still say whether the detection itself was right. The verdicts feed the retraining export.

CREATE TABLE IF NOT EXISTS violation_feedback (
    violation_id UUID PRIMARY KEY REFERENCES violations(id) ON DELETE CASCADE,
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    verdict VARCHAR(10) NOT NULL CHECK (verdict IN ('correct', 'wrong')),
    note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 500),
    actor VARCHAR(100) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE violation_feedback ENABLE ROW LEVEL SECURITY;
ALTER TABLE violation_feedback FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS violation_feedback_site_isolation_policy ON violation_feedback;
CREATE POLICY violation_feedback_site_isolation_policy ON violation_feedback
    FOR ALL
    TO app_runtime
    USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
    WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid);

GRANT SELECT, INSERT, UPDATE, DELETE ON violation_feedback TO app_runtime;
GRANT ALL ON violation_feedback TO app_migrator;

CREATE INDEX IF NOT EXISTS idx_violation_feedback_site_updated ON violation_feedback (site_id, updated_at DESC);
