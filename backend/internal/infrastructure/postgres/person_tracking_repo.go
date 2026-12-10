package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.PersonTrackingStore = (*DB)(nil)

const trackDesignationColumns = `id::text, site_id::text, COALESCE(person_id::text, ''),
	COALESCE(global_id, ''), designated_by, designated_at, expires_at, ended_at,
	COALESCE(end_reason, '')`

func scanTrackDesignation(sc rowScanner) (ports.TrackDesignation, error) {
	var d ports.TrackDesignation
	var expiresAt, endedAt sql.NullTime
	err := sc.Scan(&d.ID, &d.SiteID, &d.PersonID, &d.GlobalID, &d.DesignatedBy,
		&d.DesignatedAt, &expiresAt, &endedAt, &d.EndReason)
	if err != nil {
		return d, err
	}
	if expiresAt.Valid {
		v := expiresAt.Time
		d.ExpiresAt = &v
	}
	if endedAt.Valid {
		v := endedAt.Time
		d.EndedAt = &v
	}
	return d, nil
}

// StartTrackDesignation records one designation inside the site's
// tenant scope. The designation in force until now is ended in the
// same transaction — its reason is "expired" when its time box had
// already run out, else "superseded" — so the one-live-designation
// index never sees two live rows. An unknown site, or a registry
// person who is not enrolled in the site, returns ports.ErrNotFound:
// a designation never names an identity the site does not hold.
func (d *DB) StartTrackDesignation(ctx context.Context, siteID string, des ports.TrackDesignation) (ports.TrackDesignation, error) {
	var out ports.TrackDesignation
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		var person interface{}
		if des.PersonID != "" {
			var enrolled int
			if err := tx.QueryRowContext(ctx, `SELECT 1 FROM persons WHERE site_id=$1 AND id=$2`,
				siteID, des.PersonID).Scan(&enrolled); err == sql.ErrNoRows {
				return ports.ErrNotFound
			} else if err != nil {
				return err
			}
			person = des.PersonID
		}
		var cluster interface{}
		if des.GlobalID != "" {
			cluster = des.GlobalID
		}
		if _, err := tx.ExecContext(ctx, `UPDATE person_track_designations
			SET ended_at = now(), updated_at = now(),
				end_reason = CASE WHEN expires_at IS NOT NULL AND expires_at <= now()
					THEN 'expired' ELSE 'superseded' END
			WHERE site_id=$1 AND ended_at IS NULL`, siteID); err != nil {
			return err
		}
		var expires interface{}
		if des.ExpiresAt != nil {
			expires = *des.ExpiresAt
		}
		row := tx.QueryRowContext(ctx, `INSERT INTO person_track_designations
			(site_id, person_id, global_id, designated_by, designated_at, expires_at)
			VALUES ($1,$2,$3,$4,$5,$6) RETURNING `+trackDesignationColumns,
			siteID, person, cluster, des.DesignatedBy, des.DesignatedAt, expires)
		var err error
		out, err = scanTrackDesignation(row)
		return err
	})
	return out, err
}

// EndTrackDesignation closes one designation. Stopping is idempotent:
// a designation that already ended is returned as it stands, so a
// repeated stop (or a stop racing a supersede) answers the same state
// instead of an error.
func (d *DB) EndTrackDesignation(ctx context.Context, siteID, designationID, reason string) (ports.TrackDesignation, error) {
	var out ports.TrackDesignation
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		current, err := scanTrackDesignation(tx.QueryRowContext(ctx,
			`SELECT `+trackDesignationColumns+` FROM person_track_designations
			 WHERE site_id=$1 AND id=$2`, siteID, designationID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		if current.EndedAt != nil {
			out = current
			return nil
		}
		row := tx.QueryRowContext(ctx, `UPDATE person_track_designations
			SET ended_at = now(), end_reason = $3, updated_at = now()
			WHERE site_id=$1 AND id=$2 RETURNING `+trackDesignationColumns,
			siteID, designationID, reason)
		out, err = scanTrackDesignation(row)
		return err
	})
	return out, err
}

// LatestTrackDesignation returns the target's most recent designation
// in the site, in force or ended.
func (d *DB) LatestTrackDesignation(ctx context.Context, siteID, personID, globalID string) (ports.TrackDesignation, error) {
	var out ports.TrackDesignation
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var row *sql.Row
		if personID != "" {
			row = tx.QueryRowContext(ctx, `SELECT `+trackDesignationColumns+`
				FROM person_track_designations
				WHERE site_id=$1 AND person_id=$2
				ORDER BY designated_at DESC, id DESC LIMIT 1`, siteID, personID)
		} else {
			row = tx.QueryRowContext(ctx, `SELECT `+trackDesignationColumns+`
				FROM person_track_designations
				WHERE site_id=$1 AND global_id=$2
				ORDER BY designated_at DESC, id DESC LIMIT 1`, siteID, globalID)
		}
		des, err := scanTrackDesignation(row)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out = des
		return nil
	})
	return out, err
}

// ActiveTrackDesignation returns the site's designation in force now:
// not ended, and inside its time box when it has one.
func (d *DB) ActiveTrackDesignation(ctx context.Context, siteID string) (ports.TrackDesignation, error) {
	var out ports.TrackDesignation
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		des, err := scanTrackDesignation(tx.QueryRowContext(ctx, `SELECT `+trackDesignationColumns+`
			FROM person_track_designations
			WHERE site_id=$1 AND ended_at IS NULL
				AND (expires_at IS NULL OR expires_at > now())
			ORDER BY designated_at DESC, id DESC LIMIT 1`, siteID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out = des
		return nil
	})
	return out, err
}

// RecordTrackSighting stores one edge sighting inside the site's
// tenant scope. The designation must exist in the site (in force or
// ended — a late sighting completes an ended session's trail); the
// sighting's natural key makes a retried delivery a no-op.
func (d *DB) RecordTrackSighting(ctx context.Context, siteID string, sg ports.TrackSighting) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM person_track_designations
			WHERE site_id=$1 AND id=$2`, siteID, sg.DesignationID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		var floorX, floorY, person interface{}
		if sg.FloorX != nil {
			floorX = *sg.FloorX
		}
		if sg.FloorY != nil {
			floorY = *sg.FloorY
		}
		if sg.PersonID != "" {
			person = sg.PersonID
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO person_track_sightings
			(site_id, designation_id, global_id, camera_id, observed_at,
			 floor_x, floor_y, ptz_capable, person_id)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
			ON CONFLICT (designation_id, camera_id, observed_at) DO NOTHING`,
			siteID, sg.DesignationID, sg.GlobalID, sg.CameraID, sg.ObservedAt,
			floorX, floorY, sg.PTZCapable, person)
		return err
	})
}

// ListTrackSightings returns one designation's sightings oldest
// first. Camera names resolve against the site's camera registry; a
// camera that is no longer registered keeps its id and an empty name.
func (d *DB) ListTrackSightings(ctx context.Context, siteID, designationID string, limit int) ([]ports.TrackSighting, error) {
	out := []ports.TrackSighting{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT s.designation_id::text, s.global_id,
			s.camera_id, COALESCE(c.name, ''), s.observed_at, s.floor_x, s.floor_y,
			s.ptz_capable, COALESCE(s.person_id::text, '')
			FROM person_track_sightings s
			LEFT JOIN cameras c ON c.site_id = s.site_id AND c.camera_id = s.camera_id
			WHERE s.site_id=$1 AND s.designation_id=$2
			ORDER BY s.observed_at ASC, s.id ASC LIMIT $3`,
			siteID, designationID, limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var sg ports.TrackSighting
			var floorX, floorY sql.NullFloat64
			if err := rows.Scan(&sg.DesignationID, &sg.GlobalID, &sg.CameraID, &sg.CameraName,
				&sg.ObservedAt, &floorX, &floorY, &sg.PTZCapable, &sg.PersonID); err != nil {
				return err
			}
			if floorX.Valid {
				v := floorX.Float64
				sg.FloorX = &v
			}
			if floorY.Valid {
				v := floorY.Float64
				sg.FloorY = &v
			}
			out = append(out, sg)
		}
		return rows.Err()
	})
	return out, err
}
