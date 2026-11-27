package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.ZoneActivityStore = (*DB)(nil)

func (d *DB) RecordZoneActivity(ctx context.Context, siteID, cameraID, zoneID string, in []ports.ZoneInterval) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var name string
		err := tx.QueryRow(`SELECT name FROM zones WHERE site_id=$1 AND zone_id=$2 AND camera_id=$3`, siteID, zoneID, cameraID).Scan(&name)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		for _, i := range in {
			// An interval only grows: a late or repeated report never shrinks what was already stored.
			if _, err := tx.Exec(`INSERT INTO zone_occupancy (site_id, interval_id, camera_id, zone_id, zone_name, started_at, ended_at, peak_people, person_seconds, visits, closed)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
				ON CONFLICT (site_id, interval_id) DO UPDATE SET
					ended_at = GREATEST(zone_occupancy.ended_at, EXCLUDED.ended_at),
					peak_people = GREATEST(zone_occupancy.peak_people, EXCLUDED.peak_people),
					person_seconds = GREATEST(zone_occupancy.person_seconds, EXCLUDED.person_seconds),
					visits = GREATEST(zone_occupancy.visits, EXCLUDED.visits),
					closed = zone_occupancy.closed OR EXCLUDED.closed`,
				siteID, i.ID, cameraID, zoneID, name, i.StartedAt, i.EndedAt, i.PeakPeople, i.PersonSeconds, i.Visits, i.Closed); err != nil {
				return err
			}
		}
		return nil
	})
}

func (d *DB) ZoneActivity(ctx context.Context, siteID string, from, to time.Time) ([]ports.ZoneActivitySummary, error) {
	var out []ports.ZoneActivitySummary
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		// Every zone of the site is listed, including zones nobody has entered yet (they show 0, not nothing).
		rows, err := tx.Query(`
			SELECT z.zone_id, z.name, z.camera_id,
			       COALESCE(SUM(CASE WHEN o.interval_id IS NULL THEN 0 ELSE EXTRACT(EPOCH FROM LEAST(o.ended_at, $3) - GREATEST(o.started_at, $2)) END), 0),
			       COALESCE(SUM(CASE WHEN o.interval_id IS NULL THEN 0 ELSE o.person_seconds * (EXTRACT(EPOCH FROM LEAST(o.ended_at, $3) - GREATEST(o.started_at, $2)))
			                    / GREATEST(EXTRACT(EPOCH FROM o.ended_at - o.started_at), 0.001) END), 0),
			       COALESCE(SUM(o.visits), 0), COALESCE(MAX(o.peak_people), 0), COUNT(o.interval_id), MAX(o.ended_at)
			FROM zones z
			LEFT JOIN zone_occupancy o ON o.site_id = z.site_id AND o.zone_id = z.zone_id AND o.ended_at > $2 AND o.started_at < $3
			WHERE z.site_id = $1
			GROUP BY z.zone_id, z.name, z.camera_id, z.created_at
			ORDER BY z.created_at, z.zone_id`, siteID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var r ports.ZoneActivitySummary
			var last sql.NullTime
			if err := rows.Scan(&r.ZoneID, &r.ZoneName, &r.CameraID, &r.OccupiedSeconds, &r.PersonSeconds, &r.Visits, &r.PeakPeople, &r.Intervals, &last); err != nil {
				return err
			}
			if last.Valid {
				t := last.Time
				r.LastActive = &t
			}
			out = append(out, r)
		}
		return rows.Err()
	})
	return out, err
}
