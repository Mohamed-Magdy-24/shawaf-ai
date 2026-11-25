package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.AnalyticsStore = (*DB)(nil)

// metricCondition maps a report metric to a SQL condition on violations. Only fixed strings are returned.
func metricCondition(metric string) string {
	switch metric {
	case "open":
		return "UPPER(status) IN ('NEW','ACKNOWLEDGED')"
	case "resolved":
		return "UPPER(status) = 'RESOLVED'"
	case "identified":
		return "(person_id IS NOT NULL AND person_id <> '' AND person_id <> 'unidentified')"
	}
	return "TRUE"
}

func (d *DB) DailyViolationStats(ctx context.Context, siteID, tz, metric string, prevStart, start, until time.Time) (map[string]int, []ports.DailyTypeRow, error) {
	cond := metricCondition(metric)
	counts := map[string]int{}
	var byType []ports.DailyTypeRow
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, e := tx.QueryContext(ctx,
			`SELECT to_char(created_at AT TIME ZONE $2, 'YYYY-MM-DD'), count(*)
			   FROM violations WHERE site_id = $1 AND created_at >= $3 AND created_at < $4 AND `+cond+`
			  GROUP BY 1`, siteID, tz, prevStart, until)
		if e != nil {
			return e
		}
		defer rows.Close()
		for rows.Next() {
			var day string
			var c int
			if e := rows.Scan(&day, &c); e != nil {
				return e
			}
			counts[day] = c
		}
		if e := rows.Err(); e != nil {
			return e
		}
		tr, e := tx.QueryContext(ctx,
			`SELECT type, count(*), count(*) FILTER (WHERE UPPER(status)='RESOLVED'), max(created_at)
			   FROM violations WHERE site_id = $1 AND created_at >= $2 AND created_at < $3 AND `+cond+`
			  GROUP BY type ORDER BY count(*) DESC, type`, siteID, start, until)
		if e != nil {
			return e
		}
		defer tr.Close()
		for tr.Next() {
			var row ports.DailyTypeRow
			if e := tr.Scan(&row.Type, &row.Count, &row.Resolved, &row.LastAt); e != nil {
				return e
			}
			byType = append(byType, row)
		}
		return tr.Err()
	})
	return counts, byType, err
}
