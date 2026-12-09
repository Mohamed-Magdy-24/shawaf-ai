package postgres

import (
	"context"
	"database/sql"
	"encoding/json"
	"sort"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.LearningStore = (*DB)(nil)

const reviewItemColumns = `id, site_id, camera_id, camera_name, predicted_class, confidence, reason,
	snapshot_path, candidate_classes, detected_at, status, COALESCE(corrected_class, ''), decided_by, decided_at`

type rowScanner interface {
	Scan(dest ...interface{}) error
}

func scanReviewItem(sc rowScanner) (ports.ReviewItem, error) {
	var it ports.ReviewItem
	var conf sql.NullFloat64
	var classes []byte
	var decidedAt sql.NullTime
	if err := sc.Scan(&it.ID, &it.SiteID, &it.CameraID, &it.CameraName, &it.PredictedClass, &conf,
		&it.Reason, &it.SnapshotPath, &classes, &it.DetectedAt, &it.Status, &it.CorrectedClass,
		&it.DecidedBy, &decidedAt); err != nil {
		return it, err
	}
	if conf.Valid {
		v := conf.Float64
		it.Confidence = &v
	}
	if decidedAt.Valid {
		t := decidedAt.Time
		it.DecidedAt = &t
	}
	if len(classes) > 0 {
		if err := json.Unmarshal(classes, &it.CandidateClasses); err != nil {
			return it, err
		}
	}
	if it.CandidateClasses == nil {
		it.CandidateClasses = []string{}
	}
	return it, nil
}

// InsertReviewItem stores one worker-reported review item under the
// site's tenant scope, mirroring RecordProductionSnapshot: the insert
// runs inside the site transaction so the row-level policy binds it to
// the site. The worker supplies the item id and the insert ignores a
// repeated id, so a retried delivery never stores an item twice. The
// site must exist (the safety store's SetRule check): an unknown site
// returns ports.ErrNotFound instead of a foreign-key failure.
func (d *DB) InsertReviewItem(ctx context.Context, siteID string, item ports.ReviewItem) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		classes := item.CandidateClasses
		if classes == nil {
			classes = []string{}
		}
		raw, err := json.Marshal(classes)
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO learning_review_items
			(id, site_id, camera_id, camera_name, predicted_class, confidence, reason,
			 snapshot_path, candidate_classes, detected_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
			ON CONFLICT (id) DO NOTHING`,
			item.ID, siteID, item.CameraID, item.CameraName, item.PredictedClass,
			item.Confidence, item.Reason, item.SnapshotPath, raw, item.DetectedAt)
		return err
	})
}

func (d *DB) PendingReviewItems(ctx context.Context, siteID string, limit int) ([]ports.ReviewItem, int, error) {
	var out []ports.ReviewItem
	total := 0
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM learning_review_items
			WHERE site_id=$1 AND status='pending'`, siteID).Scan(&total); err != nil {
			return err
		}
		rows, err := tx.QueryContext(ctx, `SELECT `+reviewItemColumns+` FROM learning_review_items
			WHERE site_id=$1 AND status='pending' ORDER BY detected_at, id LIMIT $2`, siteID, limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			it, err := scanReviewItem(rows)
			if err != nil {
				return err
			}
			out = append(out, it)
		}
		return rows.Err()
	})
	return out, total, err
}

func (d *DB) FindReviewItem(ctx context.Context, siteID, itemID string) (ports.ReviewItem, error) {
	var out ports.ReviewItem
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		it, err := scanReviewItem(tx.QueryRowContext(ctx, `SELECT `+reviewItemColumns+`
			FROM learning_review_items WHERE site_id=$1 AND id=$2`, siteID, itemID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out = it
		return nil
	})
	return out, err
}

func (d *DB) DecideReviewItem(ctx context.Context, siteID, itemID, status, correctedClass, decidedBy string, now time.Time) (ports.ReviewItem, error) {
	var out ports.ReviewItem
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		// The decision lands only on a pending item, so a retry of the same
		// request and a race between two operators cannot double-record.
		it, err := scanReviewItem(tx.QueryRowContext(ctx, `UPDATE learning_review_items
			SET status=$3, corrected_class=NULLIF($4, ''), decided_by=$5, decided_at=$6
			WHERE site_id=$1 AND id=$2 AND status='pending'
			RETURNING `+reviewItemColumns, siteID, itemID, status, correctedClass, decidedBy, now))
		if err == nil {
			out = it
			return nil
		}
		if err != sql.ErrNoRows {
			return err
		}
		cur, ferr := scanReviewItem(tx.QueryRowContext(ctx, `SELECT `+reviewItemColumns+`
			FROM learning_review_items WHERE site_id=$1 AND id=$2`, siteID, itemID))
		if ferr == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if ferr != nil {
			return ferr
		}
		if cur.Status == status && cur.CorrectedClass == correctedClass {
			out = cur // the same decision repeated: an idempotent no-op
			return nil
		}
		return ports.ErrReviewItemAlreadyDecided
	})
	return out, err
}

func (d *DB) ReviewCounts(ctx context.Context, siteID string) (ports.ReviewCounts, error) {
	var counts ports.ReviewCounts
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT
			COUNT(*) FILTER (WHERE status = 'pending'),
			COUNT(*) FILTER (WHERE status = 'confirmed'),
			COUNT(*) FILTER (WHERE status = 'rejected'),
			COUNT(*) FILTER (WHERE status = 'corrected')
			FROM learning_review_items WHERE site_id=$1`, siteID).
			Scan(&counts.Pending, &counts.Confirmed, &counts.Rejected, &counts.Corrected)
	})
	return counts, err
}

// ModelState reads the single governed-loop record. The record is global
// (models are not per-site), so it is read on the pool like the security
// summary, not inside a site transaction.
func (d *DB) ModelState(ctx context.Context) (ports.ModelState, bool, error) {
	var st ports.ModelState
	var productionDeployed, candidateTrained, gateEvaluated, lastRetrain sql.NullTime
	var productionVersion, candidateVersion, candidateStatus, rollbackState, rollbackDetail, previousVersion sql.NullString
	var gatePassed sql.NullBool
	var baselineRate sql.NullFloat64
	var baselineSample sql.NullInt64
	var gateClasses []byte
	err := d.pool.QueryRowContext(ctx, `SELECT production_version, production_deployed_at,
		candidate_version, candidate_status, candidate_trained_at,
		gold_gate_passed, gold_gate_evaluated_at, gold_gate_classes,
		last_retrain_at, rollback_state, rollback_detail,
		previous_version, rollback_baseline_rate, rollback_baseline_sample
		FROM learning_model_state WHERE id`).Scan(&productionVersion, &productionDeployed,
		&candidateVersion, &candidateStatus, &candidateTrained,
		&gatePassed, &gateEvaluated, &gateClasses,
		&lastRetrain, &rollbackState, &rollbackDetail,
		&previousVersion, &baselineRate, &baselineSample)
	if err == sql.ErrNoRows {
		return st, false, nil
	}
	if err != nil {
		return st, false, err
	}
	st.ProductionVersion = productionVersion.String
	st.CandidateVersion = candidateVersion.String
	st.CandidateStatus = candidateStatus.String
	st.RollbackState = rollbackState.String
	st.RollbackDetail = rollbackDetail.String
	if productionDeployed.Valid {
		t := productionDeployed.Time
		st.ProductionDeployedAt = &t
	}
	if candidateTrained.Valid {
		t := candidateTrained.Time
		st.CandidateTrainedAt = &t
	}
	if gateEvaluated.Valid {
		t := gateEvaluated.Time
		st.GoldGateEvaluatedAt = &t
	}
	if lastRetrain.Valid {
		t := lastRetrain.Time
		st.LastRetrainAt = &t
	}
	st.PreviousVersion = previousVersion.String
	if baselineRate.Valid {
		v := baselineRate.Float64
		st.RollbackBaselineRate = &v
	}
	st.RollbackBaselineSample = int(baselineSample.Int64)
	if gatePassed.Valid {
		b := gatePassed.Bool
		st.GoldGatePassed = &b
	}
	if len(gateClasses) > 0 {
		if err := json.Unmarshal(gateClasses, &st.GoldGateClasses); err != nil {
			return st, false, err
		}
	}
	if st.GoldGateClasses == nil {
		st.GoldGateClasses = []ports.ClassGateMetric{}
	}
	return st, true, nil
}

// InsertDriftFlag stores one producer-reported drift flag. Since
// migration 00038 the flag table carries site_id and forces row-level
// security, so the insert runs inside the flag's own site transaction;
// the site is checked first so a flag for an unknown site earns
// ErrNotFound instead of a foreign-key failure, and the producer-supplied
// id makes a retried delivery a no-op.
func (d *DB) InsertDriftFlag(ctx context.Context, flag ports.DriftFlag) error {
	var one int
	if err := d.pool.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, flag.SiteID).Scan(&one); err == sql.ErrNoRows {
		return ports.ErrNotFound
	} else if err != nil {
		return err
	}
	return d.WithSiteTx(ctx, flag.SiteID, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `INSERT INTO learning_drift_flags
			(id, site_id, camera_id, camera_name, reason, detected_at)
			VALUES ($1,$2,$3,$4,$5,$6)
			ON CONFLICT (id) DO NOTHING`,
			flag.ID, flag.SiteID, flag.CameraID, flag.CameraName, flag.Reason, flag.DetectedAt)
		return err
	})
}

// ActiveDriftFlags lists unresolved drift flags scoped to the given
// sites, newest first. The table forces row-level security (migration
// 00038), so the read visits each site inside its own RLS context — the
// same pattern the retrain counter uses — and merges the results.
// includeUnscoped is retained for the port contract but can no longer
// surface rows: a flag with no recorded site predates site scoping, and
// the isolation policy keeps such rows invisible to the runtime role, so
// an unscoped flag can never cross tenants through this store.
func (d *DB) ActiveDriftFlags(ctx context.Context, siteIDs []string, includeUnscoped bool) ([]ports.DriftFlag, error) {
	out := []ports.DriftFlag{}
	if len(siteIDs) == 0 {
		return out, nil
	}
	tx, err := d.pool.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelReadCommitted})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	for _, siteID := range siteIDs {
		if _, err := tx.ExecContext(ctx, `SELECT set_config('app.site_id', $1, true)`, siteID); err != nil {
			return nil, err
		}
		rows, err := tx.QueryContext(ctx, `SELECT id, COALESCE(site_id::text, ''), camera_id, camera_name, reason, detected_at
			FROM learning_drift_flags
			WHERE resolved_at IS NULL
			ORDER BY detected_at DESC`)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var f ports.DriftFlag
			if err := rows.Scan(&f.ID, &f.SiteID, &f.CameraID, &f.CameraName, &f.Reason, &f.DetectedAt); err != nil {
				rows.Close()
				return nil, err
			}
			out = append(out, f)
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			return nil, err
		}
		rows.Close()
	}
	if _, err := tx.ExecContext(ctx, `SELECT set_config('app.site_id', '', true)`); err != nil {
		return nil, err
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].DetectedAt.After(out[j].DetectedAt) })
	return out, nil
}
