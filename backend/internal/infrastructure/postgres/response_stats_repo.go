package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.ResponseStatsStore = (*DB)(nil)

func (d *DB) ResponseStats(ctx context.Context, siteID string, from, to time.Time) (ports.ResponseStats, error) {
	var out ports.ResponseStats
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var med, slow sql.NullFloat64
		if err := tx.QueryRowContext(ctx, `SELECT count(*),
				count(*) FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NOT NULL),
				count(*) FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NULL AND created_at < now() - interval '1 hour'),
				percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (COALESCE(acknowledged_at, resolved_at) - created_at)))
					FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NOT NULL),
				max(extract(epoch FROM (COALESCE(acknowledged_at, resolved_at) - created_at)))
			FROM violations WHERE site_id=$1 AND created_at >= $2 AND created_at < $3`, siteID, from, to).
			Scan(&out.Total, &out.Answered, &out.Overdue, &med, &slow); err != nil {
			return err
		}
		out.Unanswered = out.Total - out.Answered
		out.Timezone = "UTC"
		var tz sql.NullString
		if e := tx.QueryRowContext(ctx, `SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&tz); e == nil && tz.Valid && tz.String != "" {
			out.Timezone = tz.String
		}
		if med.Valid && med.Float64 > 0 {
			out.MedianSec = med.Float64
		}
		if slow.Valid && slow.Float64 > 0 {
			out.SlowestSec = slow.Float64
		}
		rows, err := tx.QueryContext(ctx, `SELECT date_trunc('hour', created_at), count(*) FROM violations
			WHERE site_id=$1 AND created_at >= $2 AND created_at < $3 GROUP BY 1 ORDER BY 1`, siteID, from, to)
		if err != nil {
			return err
		}
		for rows.Next() {
			var h ports.HourCount
			if err := rows.Scan(&h.Start, &h.Count); err != nil {
				rows.Close()
				return err
			}
			out.Hours = append(out.Hours, h)
		}
		rows.Close()
		crows, err := tx.QueryContext(ctx, `SELECT camera_id, count(*) FROM violations
			WHERE site_id=$1 AND created_at >= $2 AND created_at < $3 GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 50`, siteID, from, to)
		if err != nil {
			return err
		}
		defer crows.Close()
		for crows.Next() {
			var c ports.CameraCount
			if err := crows.Scan(&c.CameraID, &c.Count); err != nil {
				return err
			}
			out.Cameras = append(out.Cameras, c)
		}
		return crows.Err()
	})
	return out, err
}
