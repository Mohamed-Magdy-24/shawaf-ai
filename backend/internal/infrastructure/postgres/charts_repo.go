package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.ChartStore = (*DB)(nil)

func siteTZ(ctx context.Context, tx *sql.Tx, siteID string) string {
	tz := "UTC"
	var z sql.NullString
	if e := tx.QueryRowContext(ctx, `SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&z); e == nil && z.Valid && z.String != "" {
		tz = z.String
	}
	if _, e := time.LoadLocation(tz); e != nil {
		tz = "UTC"
	}
	return tz
}

func (d *DB) ResponseDaily(ctx context.Context, siteID string, days int) ([]ports.ResponseDay, string, error) {
	var out []ports.ResponseDay
	tz := "UTC"
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		tz = siteTZ(ctx, tx, siteID)
		rows, err := tx.QueryContext(ctx, `WITH d AS (
				SELECT (date_trunc('day', now() AT TIME ZONE $2) - g * interval '1 day')::date AS day
				FROM generate_series($3::int - 1, 0, -1) g),
			v AS (
				SELECT (created_at AT TIME ZONE $2)::date AS day,
					count(*) AS alerts,
					count(*) FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NOT NULL) AS answered,
					count(*) FILTER (WHERE resolved_at IS NOT NULL) AS closed,
					COALESCE(percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (COALESCE(acknowledged_at, resolved_at) - created_at)))
						FILTER (WHERE COALESCE(acknowledged_at, resolved_at) IS NOT NULL), 0) AS med_answer,
					COALESCE(percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (resolved_at - created_at)))
						FILTER (WHERE resolved_at IS NOT NULL), 0) AS med_close,
					COALESCE(max(extract(epoch FROM (COALESCE(acknowledged_at, resolved_at) - created_at))), 0) AS slowest
				FROM violations WHERE site_id=$1 AND (created_at AT TIME ZONE $2)::date >= (SELECT min(day) FROM d)
				GROUP BY 1)
			SELECT to_char(d.day, 'YYYY-MM-DD'), COALESCE(v.alerts,0), COALESCE(v.answered,0), COALESCE(v.closed,0),
				COALESCE(v.med_answer,0), COALESCE(v.med_close,0), COALESCE(v.slowest,0)
			FROM d LEFT JOIN v ON v.day = d.day ORDER BY d.day`, siteID, tz, days)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var x ports.ResponseDay
			if err := rows.Scan(&x.Day, &x.Alerts, &x.Answered, &x.Closed, &x.MedianAnswerSec, &x.MedianCloseSec, &x.SlowestAnswerSec); err != nil {
				return err
			}
			if x.MedianAnswerSec < 0 {
				x.MedianAnswerSec = 0
			}
			if x.MedianCloseSec < 0 {
				x.MedianCloseSec = 0
			}
			out = append(out, x)
		}
		return rows.Err()
	})
	return out, tz, err
}

func (d *DB) ZoneDaily(ctx context.Context, siteID string, days int) ([]ports.ZoneDay, string, error) {
	var out []ports.ZoneDay
	tz := "UTC"
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		tz = siteTZ(ctx, tx, siteID)
		// Every zone of the site first, so a quiet zone still has a row.
		zr, err := tx.QueryContext(ctx, `SELECT zone_id, COALESCE(NULLIF(name,''), zone_id) FROM zones WHERE site_id=$1 ORDER BY 2, 1`, siteID)
		if err != nil {
			return err
		}
		for zr.Next() {
			var z ports.ZoneDay
			if err := zr.Scan(&z.ZoneID, &z.ZoneName); err != nil {
				zr.Close()
				return err
			}
			out = append(out, z)
		}
		zr.Close()
		rows, err := tx.QueryContext(ctx, `SELECT zone_id, max(zone_name), to_char((started_at AT TIME ZONE $2)::date, 'YYYY-MM-DD'),
				sum(visits), sum(extract(epoch FROM (ended_at - started_at))), sum(person_seconds)
			FROM zone_occupancy
			WHERE site_id=$1 AND (started_at AT TIME ZONE $2)::date >= (date_trunc('day', now() AT TIME ZONE $2) - ($3::int - 1) * interval '1 day')::date
			GROUP BY zone_id, 3 ORDER BY 3, 1`, siteID, tz, days)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var z ports.ZoneDay
			if err := rows.Scan(&z.ZoneID, &z.ZoneName, &z.Day, &z.Visits, &z.OccupiedSeconds, &z.PersonSeconds); err != nil {
				return err
			}
			out = append(out, z)
		}
		return rows.Err()
	})
	return out, tz, err
}
