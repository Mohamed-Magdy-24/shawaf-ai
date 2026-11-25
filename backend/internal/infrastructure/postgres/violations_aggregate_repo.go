package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// AggregateViolations counts a site's violations with GROUP BY queries inside one tenant
// transaction, so memory stays flat however many rows the site has.
func (d *DB) AggregateViolations(ctx context.Context, siteID string, q ports.ViolationAggregateQuery) (ports.ViolationAggregate, error) {
	out := ports.ViolationAggregate{
		Hourly: map[int]int{}, Daily: map[string]int{}, Custom: map[string]int{},
		Status: map[string]int{}, Type: map[string]int{}, Camera: map[string]int{},
		Offenders: map[string]ports.OffenderCount{},
	}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := tx.QueryRowContext(ctx, `SELECT count(*),
				count(*) FILTER (WHERE created_at >= $2),
				count(*) FILTER (WHERE created_at > $3),
				count(*) FILTER (WHERE created_at > $4)
			FROM violations WHERE site_id=$1`, siteID, q.TodayStart, q.WeekStart, q.MonthStart).
			Scan(&out.Total, &out.Today, &out.Week, &out.Month); err != nil {
			return err
		}
		each := func(query string, args []any, fn func(*sql.Rows) error) error {
			rows, err := tx.QueryContext(ctx, query, args...)
			if err != nil {
				return err
			}
			defer rows.Close()
			for rows.Next() {
				if err := fn(rows); err != nil {
					return err
				}
			}
			return rows.Err()
		}
		if err := each(`SELECT extract(hour FROM created_at AT TIME ZONE $2)::int, count(*) FROM violations
				WHERE site_id=$1 AND created_at >= $3 GROUP BY 1`, []any{siteID, q.TimeZone, q.TodayStart}, func(r *sql.Rows) error {
			var h, c int
			if err := r.Scan(&h, &c); err != nil {
				return err
			}
			out.Hourly[h] = c
			return nil
		}); err != nil {
			return err
		}
		str := func(m map[string]int) func(*sql.Rows) error {
			return func(r *sql.Rows) error {
				var k string
				var c int
				if err := r.Scan(&k, &c); err != nil {
					return err
				}
				m[k] = c
				return nil
			}
		}
		if err := each(`SELECT to_char(created_at AT TIME ZONE $2, 'YYYY-MM-DD'), count(*) FROM violations
				WHERE site_id=$1 AND created_at > $3 GROUP BY 1`, []any{siteID, q.TimeZone, q.MonthStart}, str(out.Daily)); err != nil {
			return err
		}
		if !q.CustomFrom.IsZero() {
			layout := `YYYY-MM-DD`
			if q.CustomHourly {
				layout = `YYYY-MM-DD HH24:00`
			}
			if err := each(`SELECT to_char(created_at AT TIME ZONE 'UTC', '`+layout+`'), count(*) FROM violations
				WHERE site_id=$1 AND created_at >= $2 AND created_at <= $3 GROUP BY 1`, []any{siteID, q.CustomFrom, q.CustomTo}, str(out.Custom)); err != nil {
				return err
			}
		}
		for _, g := range []struct {
			col string
			m   map[string]int
		}{{"status", out.Status}, {"type", out.Type}, {"camera_id", out.Camera}} {
			if err := each(`SELECT `+g.col+`, count(*) FROM violations WHERE site_id=$1 GROUP BY 1`, []any{siteID}, str(g.m)); err != nil {
				return err
			}
		}
		return each(`SELECT COALESCE(NULLIF(person_id,''),'unidentified'), count(*), count(*) FILTER (WHERE created_at > $2)
				FROM violations WHERE site_id=$1 GROUP BY 1`, []any{siteID, q.WeekStartForOffenders}, func(r *sql.Rows) error {
			var k string
			var o ports.OffenderCount
			if err := r.Scan(&k, &o.Total, &o.InWindow); err != nil {
				return err
			}
			out.Offenders[k] = o
			return nil
		})
	})
	return out, err
}

func (d *DB) RecentViolations(ctx context.Context, siteID string, limit int) ([]ports.ViolationRecord, error) {
	var out []ports.ViolationRecord
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT id, person_id, camera_id, site_id, type, snapshot_path, status, notes,
				created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at
				FROM violations WHERE site_id = $1 ORDER BY created_at DESC LIMIT $2`, siteID, limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var v ports.ViolationRecord
			var pID, ackBy, resBy sql.NullString
			var ackAt, resAt sql.NullTime
			if err := rows.Scan(&v.ID, &pID, &v.CameraID, &v.SiteID, &v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
				&v.CreatedAt, &v.UpdatedAt, &ackBy, &ackAt, &resBy, &resAt); err != nil {
				return err
			}
			v.PersonID, v.AcknowledgedBy, v.ResolvedBy = nullStr(pID), nullStr(ackBy), nullStr(resBy)
			v.AcknowledgedAt, v.ResolvedAt = nullTime(ackAt), nullTime(resAt)
			out = append(out, v)
		}
		return rows.Err()
	})
	return out, err
}
