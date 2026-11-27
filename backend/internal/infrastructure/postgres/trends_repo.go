package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.TrendStore = (*DB)(nil)

func (d *DB) WeeklyTrends(ctx context.Context, siteID string, weeks int) ([]ports.WeekTrend, string, error) {
	tz := "UTC"
	var out []ports.WeekTrend
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var z sql.NullString
		if e := tx.QueryRowContext(ctx, `SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&z); e == nil && z.Valid && z.String != "" {
			tz = z.String
		}
		if _, e := time.LoadLocation(tz); e != nil {
			tz = "UTC"
		}
		// Week starts, oldest first, as local dates.
		rows, err := tx.QueryContext(ctx, `SELECT to_char(w, 'YYYY-MM-DD') FROM generate_series(
				date_trunc('week', (now() AT TIME ZONE $1)) - ($2::int - 1) * interval '1 week',
				date_trunc('week', (now() AT TIME ZONE $1)), interval '1 week') w ORDER BY 1`, tz, weeks)
		if err != nil {
			return err
		}
		idx := map[string]int{}
		for rows.Next() {
			var w string
			if err := rows.Scan(&w); err != nil {
				rows.Close()
				return err
			}
			idx[w] = len(out)
			out = append(out, ports.WeekTrend{WeekStart: w})
		}
		rows.Close()
		if len(out) == 0 {
			return nil
		}
		from := out[0].WeekStart
		wk := func(col string) string {
			return `to_char(date_trunc('week', (` + col + ` AT TIME ZONE $2)), 'YYYY-MM-DD')`
		}
		scan := func(q string, fn func(w string, r *sql.Rows) error) error {
			r, err := tx.QueryContext(ctx, q, siteID, tz, from)
			if err != nil {
				return err
			}
			defer r.Close()
			for r.Next() {
				if err := fn("", r); err != nil {
					return err
				}
			}
			return r.Err()
		}
		if err := scan(`SELECT `+wk("created_at")+`, count(*),
				count(*) FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NOT NULL),
				COALESCE(percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (COALESCE(acknowledged_at, resolved_at) - created_at)))
					FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NOT NULL), 0)
			FROM violations WHERE site_id=$1 AND (created_at AT TIME ZONE $2) >= $3::date GROUP BY 1`, func(_ string, r *sql.Rows) error {
			var w string
			var a, b int
			var m float64
			if err := r.Scan(&w, &a, &b, &m); err != nil {
				return err
			}
			if i, ok := idx[w]; ok {
				out[i].Alerts, out[i].Answered, out[i].MedianResponseSec = a, b, m
			}
			return nil
		}); err != nil {
			return err
		}
		if err := scan(`SELECT `+wk("occurred_at")+`, count(*), count(*) FILTER (WHERE status='confirmed')
			FROM safety_signals WHERE site_id=$1 AND (occurred_at AT TIME ZONE $2) >= $3::date GROUP BY 1`, func(_ string, r *sql.Rows) error {
			var w string
			var a, b int
			if err := r.Scan(&w, &a, &b); err != nil {
				return err
			}
			if i, ok := idx[w]; ok {
				out[i].SafetySignals, out[i].ConfirmedSignals = a, b
			}
			return nil
		}); err != nil {
			return err
		}
		if err := scan(`SELECT `+wk("started_at")+`, COALESCE(sum(person_seconds),0)/3600.0, COALESCE(sum(visits),0)
			FROM zone_occupancy WHERE site_id=$1 AND (started_at AT TIME ZONE $2) >= $3::date GROUP BY 1`, func(_ string, r *sql.Rows) error {
			var w string
			var h float64
			var v int
			if err := r.Scan(&w, &h, &v); err != nil {
				return err
			}
			if i, ok := idx[w]; ok {
				out[i].OccupiedPersonHours, out[i].ZoneVisits = h, v
			}
			return nil
		}); err != nil {
			return err
		}
		return scan(`SELECT `+wk("bucket")+`, COALESCE(sum(in_count),0), COALESCE(sum(out_count),0)
			FROM gate_counts WHERE site_id=$1 AND (bucket AT TIME ZONE $2) >= $3::date GROUP BY 1`, func(_ string, r *sql.Rows) error {
			var w string
			var a, b int
			if err := r.Scan(&w, &a, &b); err != nil {
				return err
			}
			if i, ok := idx[w]; ok {
				out[i].GateIn, out[i].GateOut = a, b
			}
			return nil
		})
	})
	return out, tz, err
}
