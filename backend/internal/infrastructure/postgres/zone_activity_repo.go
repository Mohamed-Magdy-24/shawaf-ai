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

func (d *DB) ZoneActivityHourly(ctx context.Context, siteID string, from, to time.Time) ([]ports.ZoneHourly, string, error) {
	var out []ports.ZoneHourly
	tz := "UTC"
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var t sql.NullString
		if err := tx.QueryRow(`SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&t); err == nil && t.Valid && t.String != "" {
			tz = t.String
		}
		// Each interval is cut at the site's local hour boundaries; the visit is counted in the hour it started.
		rows, err := tx.Query(`
			WITH iv AS (
			  SELECT zone_id, zone_name, visits,
			         GREATEST(started_at, $2) AT TIME ZONE $4 AS s, LEAST(ended_at, $3) AT TIME ZONE $4 AS e,
			         started_at AT TIME ZONE $4 AS real_start
			  FROM zone_occupancy WHERE site_id=$1 AND ended_at > $2 AND started_at < $3),
			cut AS (
			  SELECT zone_id, zone_name, visits, real_start, g AS hs, s, e FROM iv,
			         generate_series(date_trunc('hour', s), date_trunc('hour', e), interval '1 hour') g)
			SELECT zone_id, MAX(zone_name), EXTRACT(HOUR FROM hs)::int,
			       SUM(GREATEST(EXTRACT(EPOCH FROM LEAST(e, hs + interval '1 hour') - GREATEST(s, hs)), 0)),
			       SUM(CASE WHEN date_trunc('hour', real_start) = hs THEN visits ELSE 0 END)::int
			FROM cut GROUP BY zone_id, EXTRACT(HOUR FROM hs) ORDER BY zone_id, 3`, siteID, from, to, tz)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var r ports.ZoneHourly
			if err := rows.Scan(&r.ZoneID, &r.ZoneName, &r.Hour, &r.OccupiedSeconds, &r.Visits); err != nil {
				return err
			}
			out = append(out, r)
		}
		return rows.Err()
	})
	return out, tz, err
}

func (d *DB) ZoneSpans(ctx context.Context, siteID string, from, to time.Time) (ports.ZoneSpanSet, error) {
	out := ports.ZoneSpanSet{Timezone: "UTC"}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var t sql.NullString
		if err := tx.QueryRow(`SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&t); err == nil && t.Valid && t.String != "" {
			out.Timezone = t.String
		}
		zr, err := tx.Query(`SELECT zone_id, name FROM zones WHERE site_id=$1 ORDER BY created_at, zone_id`, siteID)
		if err != nil {
			return err
		}
		for zr.Next() {
			var z ports.ZoneSpan
			if err := zr.Scan(&z.ZoneID, &z.ZoneName); err != nil {
				zr.Close()
				return err
			}
			out.Zones = append(out.Zones, z)
		}
		zr.Close()
		sr, err := tx.Query(`SELECT zone_id, zone_name, started_at, ended_at FROM zone_occupancy
			WHERE site_id=$1 AND ended_at > $2 AND started_at < $3 ORDER BY started_at`, siteID, from, to)
		if err != nil {
			return err
		}
		defer sr.Close()
		for sr.Next() {
			var z ports.ZoneSpan
			if err := sr.Scan(&z.ZoneID, &z.ZoneName, &z.Start, &z.End); err != nil {
				return err
			}
			out.Spans = append(out.Spans, z)
		}
		return sr.Err()
	})
	return out, err
}

var _ ports.ShiftStore = (*DB)(nil)

func (d *DB) ListShifts(ctx context.Context, siteID string) ([]ports.Shift, error) {
	var out []ports.Shift
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT shift_id::text, name, start_minute, end_minute FROM site_shifts WHERE site_id=$1 ORDER BY position, start_minute`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var s ports.Shift
			if err := rows.Scan(&s.ID, &s.Name, &s.StartMin, &s.EndMin); err != nil {
				return err
			}
			out = append(out, s)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) ReplaceShifts(ctx context.Context, siteID string, shifts []ports.Shift) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if _, err := tx.Exec(`DELETE FROM site_shifts WHERE site_id=$1`, siteID); err != nil {
			return err
		}
		for i, s := range shifts {
			if _, err := tx.Exec(`INSERT INTO site_shifts (site_id, name, start_minute, end_minute, position) VALUES ($1,$2,$3,$4,$5)`,
				siteID, s.Name, s.StartMin, s.EndMin, i); err != nil {
				return err
			}
		}
		return nil
	})
}
