-- 00038: completion of the governed self-learning loop (design doc s.6).
-- Migration 00034 built the storage the review tray reads — the queue, the
-- single model-state record, the drift flags — but left the loop open:
-- nothing enqueued a retrain when the decided feedback pool grew, no gate
-- evaluation was ever recorded, promotion/rollback had no storage to act
-- on, and learning_drift_flags carried no site_id, so model-status could
-- not scope flags to a caller's sites (the security pass served them to
-- admins only as an interim mitigation). This migration closes the loop:
--
-- * learning_retrain_jobs — one row per triggered retrain. A partial
--   unique index keeps at most one open (queued/claimed) job: the trigger
--   is idempotent under retries and races, a second enqueue while a job
--   is open is a no-op.
-- * learning_model_versions — the version registry. Every candidate the
--   pipeline registers lands here with its gold-set metrics; exactly the
--   row whose status is 'production' is the deployed model. Promotion is
--   a status swap inside one transaction, never a pointer edited by hand.
-- * learning_gate_evaluations — the immutable record of every gold-gate
--   verdict: candidate metrics, the production metrics they were compared
--   against, and the server's own verdict. Promotion refuses a candidate
--   with no passing evaluation on record — the gate cannot be skipped by
--   asking nicely.
-- * learning_model_state gains previous_version (the rollback target) and
--   the false-alarm baseline recorded at promotion time, which the 24 h
--   rollback watch compares live operator verdicts against.
-- * learning_drift_flags gains site_id. The drift producer records the
--   site with every flag from now on; model-status scopes flags to the
--   caller's sites. Legacy rows keep a NULL site_id and stay admin-only:
--   an unscoped flag names a camera whose site is unknown, so it is never
--   served across tenants.
-- The loop tables are global like learning_model_state (models are not
-- per-site), so they carry no row-level policy; access is through the
-- store, behind the worker-token and operator routes. The exception is
-- learning_drift_flags: gaining site_id makes it a tenant table, so it
-- takes the standard tenant treatment below (forced row-level security
-- with the site isolation policy, the same shape as 00034) and the store
-- reads and writes it inside each site's RLS context. The one widening
-- against 00034: app_runtime gains INSERT/UPDATE on learning_model_state,
-- because promotion, gate recording and rollback are state transitions
-- the API itself now performs — always through the governed endpoints in
-- learning_loop_handlers.go, each one audit-logged. 00034's "written by
-- the training pipeline, never by an operator request" becomes "written
-- only through the governed loop endpoints".
CREATE TABLE IF NOT EXISTS learning_retrain_jobs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    trigger_class VARCHAR(100) NOT NULL,
    decided_count INTEGER NOT NULL CHECK (decided_count >= 0),
    threshold INTEGER NOT NULL CHECK (threshold > 0),
    status VARCHAR(20) NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'claimed', 'done', 'failed')),
    candidate_version VARCHAR(100) NOT NULL DEFAULT '',
    detail TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    claimed_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_learning_retrain_jobs_one_open
    ON learning_retrain_jobs ((true)) WHERE status IN ('queued', 'claimed');
CREATE INDEX IF NOT EXISTS idx_learning_retrain_jobs_created
    ON learning_retrain_jobs (created_at DESC);
CREATE TABLE IF NOT EXISTS learning_model_versions (
    version VARCHAR(100) PRIMARY KEY,
    status VARCHAR(20) NOT NULL DEFAULT 'candidate' CHECK (status IN ('candidate', 'production', 'retired', 'rolled_back')),
    artifact_ref TEXT NOT NULL DEFAULT '',
    metrics JSONB NOT NULL DEFAULT '[]',
    trained_at TIMESTAMPTZ,
    deployed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS learning_gate_evaluations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    candidate_version VARCHAR(100) NOT NULL,
    production_version VARCHAR(100),
    passed BOOLEAN NOT NULL,
    detail TEXT NOT NULL DEFAULT '',
    classes JSONB NOT NULL DEFAULT '[]',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_learning_gate_evaluations_candidate
    ON learning_gate_evaluations (candidate_version, created_at DESC);
ALTER TABLE learning_model_state
    ADD COLUMN IF NOT EXISTS previous_version VARCHAR(100),
    ADD COLUMN IF NOT EXISTS rollback_baseline_rate DOUBLE PRECISION,
    ADD COLUMN IF NOT EXISTS rollback_baseline_sample INTEGER NOT NULL DEFAULT 0;
ALTER TABLE learning_drift_flags
    ADD COLUMN IF NOT EXISTS site_id UUID REFERENCES sites(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS idx_learning_drift_flags_site_active
    ON learning_drift_flags (site_id, detected_at DESC) WHERE resolved_at IS NULL;
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['learning_drift_flags'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON learning_retrain_jobs, learning_model_versions TO app_runtime;
GRANT SELECT, INSERT ON learning_gate_evaluations TO app_runtime;
GRANT INSERT, UPDATE ON learning_model_state TO app_runtime;
GRANT INSERT ON learning_drift_flags TO app_runtime;
GRANT ALL ON learning_retrain_jobs, learning_model_versions, learning_gate_evaluations TO app_migrator;
