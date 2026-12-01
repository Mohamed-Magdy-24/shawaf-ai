package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.FeedbackStore = (*DB)(nil)

// effectiveVerdict is the operator's verdict, or "wrong" for an alarm that was dismissed as a false positive.
const effectiveVerdict = `COALESCE(f.verdict, CASE WHEN v.status = 'FALSE_POSITIVE' THEN 'wrong' END)`

func (d *DB) SetViolationFeedback(ctx context.Context, siteID, violationID, verdict, note, actor string, now time.Time) (ports.ViolationFeedback, error) {
	out := ports.ViolationFeedback{ViolationID: violationID, SiteID: siteID, Verdict: verdict, Note: note, Actor: actor, UpdatedAt: now}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var exists bool
		if err := tx.QueryRowContext(ctx, `SELECT true FROM violations WHERE id=$1 AND site_id=$2`, violationID, siteID).Scan(&exists); err != nil {
			if err == sql.ErrNoRows {
				return ports.ErrNotFound
			}
			return err
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO violation_feedback (violation_id, site_id, verdict, note, actor, created_at, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$6)
			ON CONFLICT (violation_id) DO UPDATE SET verdict=EXCLUDED.verdict, note=EXCLUDED.note, actor=EXCLUDED.actor, updated_at=EXCLUDED.updated_at`,
			violationID, siteID, verdict, note, actor, now)
		return err
	})
	return out, err
}

func (d *DB) GetViolationFeedback(ctx context.Context, siteID, violationID string) (ports.ViolationFeedback, bool, error) {
	var out ports.ViolationFeedback
	found := false
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		err := tx.QueryRowContext(ctx, `SELECT violation_id::text, site_id::text, verdict, note, actor, updated_at
			FROM violation_feedback WHERE violation_id=$1 AND site_id=$2`, violationID, siteID).
			Scan(&out.ViolationID, &out.SiteID, &out.Verdict, &out.Note, &out.Actor, &out.UpdatedAt)
		if err == sql.ErrNoRows {
			return nil
		}
		found = err == nil
		return err
	})
	return out, found, err
}

func (d *DB) FeedbackSummary(ctx context.Context, siteID string, since time.Time) ([]ports.FeedbackTypeStats, error) {
	out := []ports.FeedbackTypeStats{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT v.type,
				count(*) FILTER (WHERE `+effectiveVerdict+` = 'correct'),
				count(*) FILTER (WHERE `+effectiveVerdict+` = 'wrong'),
				count(*)
			FROM violations v LEFT JOIN violation_feedback f ON f.violation_id = v.id
			WHERE v.site_id = $1 AND ($2::timestamptz IS NULL OR v.created_at >= $2)
			GROUP BY v.type ORDER BY v.type`, siteID, nullableTime(since))
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var s ports.FeedbackTypeStats
			if err := rows.Scan(&s.Type, &s.Correct, &s.Wrong, &s.Total); err != nil {
				return err
			}
			s.Reviewed = s.Correct + s.Wrong
			out = append(out, s)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) FeedbackExportRows(ctx context.Context, siteID string, f ports.FeedbackExportFilter) ([]ports.FeedbackRow, error) {
	out := []ports.FeedbackRow{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT v.id::text, v.type, v.camera_id, v.snapshot_path, v.created_at,
				`+effectiveVerdict+`, CASE WHEN f.verdict IS NOT NULL THEN 'operator' WHEN v.status = 'FALSE_POSITIVE' THEN 'dismissed' END,
				e.confidence,
				($3::real IS NOT NULL AND e.confidence IS NOT NULL AND e.confidence < $3)
			FROM violations v
			LEFT JOIN violation_feedback f ON f.violation_id = v.id
			LEFT JOIN events e ON e.site_id = v.site_id AND e.event_id = v.event_id AND e.occurred_at = v.event_occurred_at
			WHERE v.site_id = $1 AND ($2::timestamptz IS NULL OR v.created_at >= $2) AND v.snapshot_path <> ''
			  AND (`+effectiveVerdict+` IS NOT NULL OR ($3::real IS NOT NULL AND e.confidence IS NOT NULL AND e.confidence < $3))
			ORDER BY v.created_at DESC LIMIT $4`, siteID, nullableTime(f.Since), f.UncertainBelow, f.Limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var r ports.FeedbackRow
			var verdict, source sql.NullString
			var conf sql.NullFloat64
			if err := rows.Scan(&r.ViolationID, &r.Type, &r.CameraID, &r.SnapshotPath, &r.CreatedAt, &verdict, &source, &conf, &r.Uncertain); err != nil {
				return err
			}
			r.Verdict, r.Source = verdict.String, source.String
			if conf.Valid {
				c := float32(conf.Float64)
				r.Confidence = &c
			}
			out = append(out, r)
		}
		return rows.Err()
	})
	return out, err
}

func nullableTime(t time.Time) interface{} {
	if t.IsZero() {
		return nil
	}
	return t
}
