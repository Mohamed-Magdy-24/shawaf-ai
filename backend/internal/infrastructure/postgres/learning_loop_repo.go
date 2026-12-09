package postgres

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.LearningLoopStore = (*DB)(nil)

const retrainJobColumns = `id, trigger_class, decided_count, threshold, status,
	candidate_version, detail, created_at, claimed_at, finished_at`

func scanRetrainJob(sc rowScanner) (ports.RetrainJob, error) {
	var j ports.RetrainJob
	var claimed, finished sql.NullTime
	if err := sc.Scan(&j.ID, &j.TriggerClass, &j.DecidedCount, &j.Threshold, &j.Status,
		&j.CandidateVersion, &j.Detail, &j.CreatedAt, &claimed, &finished); err != nil {
		return j, err
	}
	if claimed.Valid {
		t := claimed.Time
		j.ClaimedAt = &t
	}
	if finished.Valid {
		t := finished.Time
		j.FinishedAt = &t
	}
	return j, nil
}

// MaybeEnqueueRetrain counts decided items per effective class since the
// later of the last recorded retrain and the newest job (a finished job's
// pool is spent; an open job's pool is already spoken for), then enqueues
// when the largest pool reaches the threshold. The partial unique index
// on open jobs is the idempotency mechanism: a concurrent trigger stores
// nothing twice, and the open job is read back and reported instead.
func (d *DB) MaybeEnqueueRetrain(ctx context.Context, threshold int, now time.Time) (ports.RetrainJob, bool, error) {
	var job ports.RetrainJob
	enqueued := false
	err := d.withPoolTx(ctx, func(tx *sql.Tx) error {
		var since time.Time
		if err := tx.QueryRowContext(ctx, `SELECT GREATEST(
			COALESCE((SELECT last_retrain_at FROM learning_model_state WHERE id), 'epoch'::timestamptz),
			COALESCE((SELECT MAX(created_at) FROM learning_retrain_jobs), 'epoch'::timestamptz))`).Scan(&since); err != nil {
			return err
		}
		// The pool spans every site: the model is global, so the trigger
		// counts the global decided pool. learning_review_items is under
		// row-level security per site, so the count runs site by site
		// inside each site's tenant scope and is summed here.
		siteRows, err := tx.QueryContext(ctx, `SELECT id::text FROM sites WHERE is_active`)
		if err != nil {
			return err
		}
		var siteIDs []string
		for siteRows.Next() {
			var id string
			if err := siteRows.Scan(&id); err != nil {
				siteRows.Close()
				return err
			}
			siteIDs = append(siteIDs, id)
		}
		siteRows.Close()
		if err := siteRows.Err(); err != nil {
			return err
		}
		counts := map[string]int{}
		for _, siteID := range siteIDs {
			if _, err := tx.ExecContext(ctx, `SELECT set_config('app.site_id', $1, true)`, siteID); err != nil {
				return err
			}
			rows, err := tx.QueryContext(ctx, `SELECT COALESCE(NULLIF(corrected_class, ''), predicted_class) AS class, COUNT(*)
				FROM learning_review_items
				WHERE status <> 'pending' AND decided_at > $1
				GROUP BY class`, since)
			if err != nil {
				return err
			}
			for rows.Next() {
				var class string
				var n int
				if err := rows.Scan(&class, &n); err != nil {
					rows.Close()
					return err
				}
				counts[class] += n
			}
			rows.Close()
			if err := rows.Err(); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `SELECT set_config('app.site_id', '', true)`); err != nil {
			return err
		}
		bestClass, bestCount := "", 0
		for class, n := range counts {
			if n > bestCount || (n == bestCount && class < bestClass) {
				bestClass, bestCount = class, n
			}
		}
		open, err := scanRetrainJob(tx.QueryRowContext(ctx, `SELECT `+retrainJobColumns+`
			FROM learning_retrain_jobs WHERE status IN ('queued', 'claimed')
			ORDER BY created_at DESC LIMIT 1`))
		if err == nil {
			job = open
			return nil // a job is already open; its pool is spoken for
		}
		if err != sql.ErrNoRows {
			return err
		}
		if bestCount < threshold {
			return nil
		}
		j, err := scanRetrainJob(tx.QueryRowContext(ctx, `INSERT INTO learning_retrain_jobs
			(trigger_class, decided_count, threshold, created_at)
			VALUES ($1, $2, $3, $4)
			ON CONFLICT DO NOTHING
			RETURNING `+retrainJobColumns, bestClass, bestCount, threshold, now))
		if err == sql.ErrNoRows {
			return nil // a concurrent trigger won the insert; nothing to report
		}
		if err != nil {
			return err
		}
		job = j
		enqueued = true
		return nil
	})
	return job, enqueued, err
}

func (d *DB) ListRetrainJobs(ctx context.Context, limit int) ([]ports.RetrainJob, error) {
	rows, err := d.pool.QueryContext(ctx, `SELECT `+retrainJobColumns+`
		FROM learning_retrain_jobs ORDER BY created_at DESC LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ports.RetrainJob{}
	for rows.Next() {
		j, err := scanRetrainJob(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, j)
	}
	return out, rows.Err()
}

func (d *DB) ClaimRetrainJob(ctx context.Context, jobID string, now time.Time) (ports.RetrainJob, error) {
	job, err := scanRetrainJob(d.pool.QueryRowContext(ctx, `UPDATE learning_retrain_jobs
		SET status='claimed', claimed_at=$2
		WHERE id=$1 AND status='queued'
		RETURNING `+retrainJobColumns, jobID, now))
	if err == sql.ErrNoRows {
		return ports.RetrainJob{}, ports.ErrRetrainJobNotOpen
	}
	return job, err
}

// FinishRetrainJob closes a claimed job. On success with a candidate
// version it also registers the candidate and points the model-state
// record at it (status 'training' until its gate evaluation lands), and
// stamps last_retrain_at — the trigger's pool boundary moves with it.
func (d *DB) FinishRetrainJob(ctx context.Context, jobID string, ok bool, candidateVersion, detail string, now time.Time) (ports.RetrainJob, error) {
	var job ports.RetrainJob
	err := d.withPoolTx(ctx, func(tx *sql.Tx) error {
		status := ports.RetrainJobFailed
		if ok {
			status = ports.RetrainJobDone
		}
		j, err := scanRetrainJob(tx.QueryRowContext(ctx, `UPDATE learning_retrain_jobs
			SET status=$2, candidate_version=$3, detail=$4, finished_at=$5
			WHERE id=$1 AND status='claimed'
			RETURNING `+retrainJobColumns, jobID, status, candidateVersion, detail, now))
		if err == sql.ErrNoRows {
			return ports.ErrRetrainJobNotOpen
		}
		if err != nil {
			return err
		}
		job = j
		if !ok || candidateVersion == "" {
			return nil
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO learning_model_versions (version, status)
			VALUES ($1, 'candidate')
			ON CONFLICT (version) DO NOTHING`, candidateVersion); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO learning_model_state
			(id, candidate_version, candidate_status, candidate_trained_at, last_retrain_at, updated_at)
			VALUES (true, $1, 'training', $2, $2, $2)
			ON CONFLICT (id) DO UPDATE SET
				candidate_version = EXCLUDED.candidate_version,
				candidate_status = EXCLUDED.candidate_status,
				candidate_trained_at = EXCLUDED.candidate_trained_at,
				last_retrain_at = EXCLUDED.last_retrain_at,
				updated_at = EXCLUDED.updated_at`, candidateVersion, now)
		return err
	})
	return job, err
}

// ProductionMetrics reads the registry row currently marked production.
func (d *DB) ProductionMetrics(ctx context.Context) (string, []ports.ClassGateMetric, bool, error) {
	var version string
	var raw []byte
	err := d.pool.QueryRowContext(ctx, `SELECT version, metrics FROM learning_model_versions
		WHERE status='production' ORDER BY deployed_at DESC NULLS LAST LIMIT 1`).Scan(&version, &raw)
	if err == sql.ErrNoRows {
		return "", nil, false, nil
	}
	if err != nil {
		return "", nil, false, err
	}
	metrics := []ports.ClassGateMetric{}
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &metrics); err != nil {
			return "", nil, false, err
		}
	}
	return version, metrics, true, nil
}

// RecordGateEvaluation stores the verdict and reflects it on the
// candidate's registry row (its metrics) and the model-state record
// (candidate status + the gold-gate block the model-status endpoint
// serves). The evaluation row itself is never updated afterwards.
func (d *DB) RecordGateEvaluation(ctx context.Context, eval ports.GateEvaluation, now time.Time) error {
	return d.withPoolTx(ctx, func(tx *sql.Tx) error {
		raw, err := json.Marshal(eval.Classes)
		if err != nil {
			return err
		}
		var status string
		if err := tx.QueryRowContext(ctx, `SELECT status FROM learning_model_versions WHERE version=$1`,
			eval.CandidateVersion).Scan(&status); err == sql.ErrNoRows {
			return ports.ErrCandidateNotFound
		} else if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE learning_model_versions
			SET metrics=$2, updated_at=$3 WHERE version=$1`, eval.CandidateVersion, raw, now); err != nil {
			return err
		}
		prodVersion := sql.NullString{String: eval.ProductionVersion, Valid: eval.ProductionVersion != ""}
		if _, err := tx.ExecContext(ctx, `INSERT INTO learning_gate_evaluations
			(candidate_version, production_version, passed, detail, classes, created_at)
			VALUES ($1,$2,$3,$4,$5,$6)`,
			eval.CandidateVersion, prodVersion, eval.Passed, eval.Detail, raw, now); err != nil {
			return err
		}
		candidateStatus := ports.CandidateStatusGateFailed
		if eval.Passed {
			candidateStatus = ports.CandidateStatusGatePassed
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO learning_model_state
			(id, candidate_version, candidate_status, gold_gate_passed, gold_gate_evaluated_at, gold_gate_classes, updated_at)
			VALUES (true, $1, $2, $3, $4, $5, $4)
			ON CONFLICT (id) DO UPDATE SET
				candidate_version = EXCLUDED.candidate_version,
				candidate_status = EXCLUDED.candidate_status,
				gold_gate_passed = EXCLUDED.gold_gate_passed,
				gold_gate_evaluated_at = EXCLUDED.gold_gate_evaluated_at,
				gold_gate_classes = EXCLUDED.gold_gate_classes,
				updated_at = EXCLUDED.updated_at`,
			eval.CandidateVersion, candidateStatus, eval.Passed, now, raw)
		return err
	})
}

// RegisterBaseline writes the metrics of the version already in
// production onto its registry row, creating the row from the
// model-state record when the registry has never seen it. Any other
// version is refused: a baseline is only meaningful for the deployed
// model.
func (d *DB) RegisterBaseline(ctx context.Context, version string, metrics []ports.ClassGateMetric, artifactRef string, now time.Time) error {
	return d.withPoolTx(ctx, func(tx *sql.Tx) error {
		var production sql.NullString
		if err := tx.QueryRowContext(ctx, `SELECT production_version FROM learning_model_state WHERE id`).Scan(&production); err != nil && err != sql.ErrNoRows {
			return err
		}
		if !production.Valid || production.String != version {
			return ports.ErrCandidateNotFound
		}
		raw, err := json.Marshal(metrics)
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO learning_model_versions
			(version, status, artifact_ref, metrics, deployed_at, updated_at)
			VALUES ($1, 'production', $2, $3,
				(SELECT production_deployed_at FROM learning_model_state WHERE id), $4)
			ON CONFLICT (version) DO UPDATE SET
				metrics = EXCLUDED.metrics,
				artifact_ref = CASE WHEN EXCLUDED.artifact_ref <> '' THEN EXCLUDED.artifact_ref ELSE learning_model_versions.artifact_ref END,
				updated_at = EXCLUDED.updated_at`, version, artifactRef, raw, now)
		return err
	})
}

// PromoteCandidate performs the whole deploy transition in one
// transaction, after checking the gate record: the candidate must hold a
// passing evaluation against the production version it replaces. The
// registry swap, the model-state pointer, the rollback target and the
// freshly opened rollback watch (with the baseline the caller measured)
// all move together or not at all.
func (d *DB) PromoteCandidate(ctx context.Context, candidateVersion string, baselineRate *float64, baselineSample int, now time.Time) (ports.ModelState, error) {
	var out ports.ModelState
	err := d.withPoolTx(ctx, func(tx *sql.Tx) error {
		var status string
		if err := tx.QueryRowContext(ctx, `SELECT status FROM learning_model_versions WHERE version=$1`,
			candidateVersion).Scan(&status); err == sql.ErrNoRows {
			return ports.ErrCandidateNotFound
		} else if err != nil {
			return err
		}
		var current sql.NullString
		if err := tx.QueryRowContext(ctx, `SELECT production_version FROM learning_model_state WHERE id`).Scan(&current); err != nil && err != sql.ErrNoRows {
			return err
		}
		var passedCount int
		if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM learning_gate_evaluations
			WHERE candidate_version=$1 AND passed
			  AND production_version IS NOT DISTINCT FROM $2`,
			candidateVersion, current).Scan(&passedCount); err != nil {
			return err
		}
		if passedCount == 0 {
			return ports.ErrGateNotPassed
		}
		if current.Valid && current.String != "" {
			if _, err := tx.ExecContext(ctx, `UPDATE learning_model_versions
				SET status='retired', updated_at=$2 WHERE version=$1`, current.String, now); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `UPDATE learning_model_versions
			SET status='production', deployed_at=$2, updated_at=$2 WHERE version=$1`, candidateVersion, now); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO learning_model_state
			(id, production_version, production_deployed_at, previous_version,
			 candidate_version, candidate_status, rollback_state, rollback_detail,
			 rollback_baseline_rate, rollback_baseline_sample, updated_at)
			VALUES (true, $1, $2, $3, NULL, 'promoted', 'monitoring', '', $4, $5, $2)
			ON CONFLICT (id) DO UPDATE SET
				production_version = EXCLUDED.production_version,
				production_deployed_at = EXCLUDED.production_deployed_at,
				previous_version = EXCLUDED.previous_version,
				candidate_version = NULL,
				candidate_status = 'promoted',
				rollback_state = 'monitoring',
				rollback_detail = '',
				rollback_baseline_rate = EXCLUDED.rollback_baseline_rate,
				rollback_baseline_sample = EXCLUDED.rollback_baseline_sample,
				updated_at = EXCLUDED.updated_at`,
			candidateVersion, now, current, baselineRate, baselineSample)
		return err
	})
	if err != nil {
		return out, err
	}
	state, _, err := d.ModelState(ctx)
	return state, err
}

// Rollback reverts the deploy pointer to the previous production
// version. The reverted version is marked rolled_back in the registry
// (never silently reused as a candidate), the restored version becomes
// production again, and the watch closes in the rolled_back state with
// the caller's detail.
func (d *DB) Rollback(ctx context.Context, detail string, now time.Time) (ports.ModelState, error) {
	var out ports.ModelState
	err := d.withPoolTx(ctx, func(tx *sql.Tx) error {
		var current, previous sql.NullString
		if err := tx.QueryRowContext(ctx, `SELECT production_version, previous_version
			FROM learning_model_state WHERE id`).Scan(&current, &previous); err != nil {
			if err == sql.ErrNoRows {
				return ports.ErrNoPreviousModel
			}
			return err
		}
		if !previous.Valid || previous.String == "" {
			return ports.ErrNoPreviousModel
		}
		if current.Valid && current.String != "" {
			if _, err := tx.ExecContext(ctx, `UPDATE learning_model_versions
				SET status='rolled_back', updated_at=$2 WHERE version=$1`, current.String, now); err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `UPDATE learning_model_versions
			SET status='production', deployed_at=$2, updated_at=$2 WHERE version=$1`, previous.String, now); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `UPDATE learning_model_state SET
			production_version=$1, production_deployed_at=$2, previous_version=NULL,
			rollback_state='rolled_back', rollback_detail=$3,
			rollback_baseline_rate=NULL, rollback_baseline_sample=0, updated_at=$2
			WHERE id`, previous.String, now, detail)
		return err
	})
	if err != nil {
		return out, err
	}
	state, _, err := d.ModelState(ctx)
	return state, err
}

func (d *DB) CloseRollbackWatch(ctx context.Context, detail string, now time.Time) error {
	_, err := d.pool.ExecContext(ctx, `UPDATE learning_model_state
		SET rollback_state='none', rollback_detail=$1, updated_at=$2
		WHERE id AND rollback_state='monitoring'`, detail, now)
	return err
}

// FeedbackStats counts operator verdicts over violations created in
// [since, until) inside the site's tenant scope, using the feedback
// store's effective verdict (an explicit verdict, or "wrong" for an
// alarm dismissed as a false positive).
func (d *DB) FeedbackStats(ctx context.Context, siteID string, since, until time.Time) (int, int, error) {
	wrong, total := 0, 0
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT
			COUNT(*) FILTER (WHERE `+effectiveVerdict+` = 'wrong'),
			COUNT(*) FILTER (WHERE `+effectiveVerdict+` IS NOT NULL)
			FROM violations v LEFT JOIN violation_feedback f ON f.violation_id = v.id
			WHERE v.site_id = $1 AND v.created_at >= $2 AND v.created_at < $3`,
			siteID, since, until).Scan(&wrong, &total)
	})
	return wrong, total, err
}

// withPoolTx runs fn inside a transaction on the pool (the global
// learning tables carry no row-level policy, so no site GUC is set —
// the one method that needs tenant scope, MaybeEnqueueRetrain, sets it
// per site inside its own transaction).
func (d *DB) withPoolTx(ctx context.Context, fn func(tx *sql.Tx) error) error {
	tx, err := d.pool.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}
