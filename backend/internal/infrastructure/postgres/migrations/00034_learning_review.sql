-- 00034: governed self-learning storage. learning_review_items is the review
-- queue behind the model-learning tray: detections the model was unsure about
-- (reason 'low_confidence') plus the random spot-check sample of confident
-- inferences (reason 'spot_check'). An operator decision turns a pending item
-- into a verified positive (status 'confirmed'), a hard negative ('rejected')
-- or a verified positive under a corrected label ('corrected'); the decision
-- and its decider are kept, so the feedback pool stays auditable.
-- learning_model_state is the single governed-loop record (production and
-- candidate versions, the gold-set gate outcome, the rollback watch), and
-- learning_drift_flags lists cameras whose confidence distribution shifted.
-- Both are written by the training pipeline, never by an operator request.
-- Nothing is written by a worker yet: the queue producer is wired
-- separately, so until then the tables are empty and the endpoints answer
-- honest empty states.
CREATE TABLE IF NOT EXISTS learning_review_items (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    camera_id VARCHAR(100) NOT NULL DEFAULT '',
    camera_name VARCHAR(200) NOT NULL DEFAULT '',
    predicted_class VARCHAR(100) NOT NULL,
    confidence DOUBLE PRECISION CHECK (confidence IS NULL OR (confidence >= 0 AND confidence <= 1)),
    reason VARCHAR(20) NOT NULL DEFAULT 'low_confidence' CHECK (reason IN ('low_confidence', 'spot_check')),
    snapshot_path TEXT NOT NULL DEFAULT '',
    candidate_classes JSONB NOT NULL DEFAULT '[]',
    detected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    status VARCHAR(20) NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'rejected', 'corrected')),
    corrected_class VARCHAR(100),
    decided_by VARCHAR(100) NOT NULL DEFAULT '',
    decided_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_learning_review_items_site_status ON learning_review_items (site_id, status, detected_at);
CREATE TABLE IF NOT EXISTS learning_model_state (
    id BOOLEAN PRIMARY KEY DEFAULT true CHECK (id),
    production_version VARCHAR(100),
    production_deployed_at TIMESTAMPTZ,
    candidate_version VARCHAR(100),
    candidate_status VARCHAR(20) CHECK (candidate_status IS NULL OR candidate_status IN ('training', 'evaluating', 'gate_passed', 'gate_failed', 'promoted', 'rejected')),
    candidate_trained_at TIMESTAMPTZ,
    gold_gate_passed BOOLEAN,
    gold_gate_evaluated_at TIMESTAMPTZ,
    gold_gate_classes JSONB NOT NULL DEFAULT '[]',
    last_retrain_at TIMESTAMPTZ,
    rollback_state VARCHAR(20) CHECK (rollback_state IS NULL OR rollback_state IN ('none', 'monitoring', 'rolled_back')),
    rollback_detail TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS learning_drift_flags (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    camera_id VARCHAR(100) NOT NULL,
    camera_name VARCHAR(200) NOT NULL DEFAULT '',
    reason TEXT NOT NULL DEFAULT '',
    detected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    resolved_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_learning_drift_flags_active ON learning_drift_flags (detected_at DESC) WHERE resolved_at IS NULL;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['learning_review_items'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON learning_review_items TO app_runtime;
GRANT ALL ON learning_review_items TO app_migrator;
-- The loop record and the drift flags are global (models and drift are not
-- per-site) and pipeline-written: the API only ever reads them.
GRANT SELECT ON learning_model_state, learning_drift_flags TO app_runtime;
GRANT ALL ON learning_model_state, learning_drift_flags TO app_migrator;
