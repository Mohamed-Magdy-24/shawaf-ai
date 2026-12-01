package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.EvidenceCleaner = (*DB)(nil)

// evidenceFiles lists the files one violation owns: the snapshot, its clip and its unmarked frame.
func evidenceFiles(snapshot string) []string {
	if snapshot == "" {
		return nil
	}
	return []string{snapshot, withExt(snapshot, ".mp4"), ports.CleanFramePath(snapshot)}
}

func withExt(p, ext string) string {
	for i := len(p) - 1; i >= 0 && p[i] != '/'; i-- {
		if p[i] == '.' {
			return p[:i] + ext
		}
	}
	return p + ext
}

func (d *DB) DeleteViolation(ctx context.Context, siteID, violationID string) (ports.CleanedEvidence, bool, error) {
	var out ports.CleanedEvidence
	found := false
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var snapshot string
		var eventID sql.NullString
		var occurred sql.NullTime
		var incident sql.NullString
		err := tx.QueryRowContext(ctx, `DELETE FROM violations WHERE id=$1 AND site_id=$2
			RETURNING snapshot_path, event_id, event_occurred_at, incident_id::text`, violationID, siteID).
			Scan(&snapshot, &eventID, &occurred, &incident)
		if err == sql.ErrNoRows {
			return nil
		}
		if err != nil {
			return err
		}
		found = true
		out.Violations = 1
		out.Files = append(out.Files, evidenceFiles(snapshot)...)
		if eventID.Valid && occurred.Valid {
			res, e := tx.ExecContext(ctx, `DELETE FROM events WHERE site_id=$1 AND event_id=$2 AND occurred_at=$3`, siteID, eventID.String, occurred.Time)
			if e != nil {
				return e
			}
			n, _ := res.RowsAffected()
			out.Events = int(n)
		}
		if incident.Valid {
			return d.dropOrphanIncidents(ctx, tx, siteID, &out)
		}
		return nil
	})
	return out, found, err
}

func (d *DB) CleanViolations(ctx context.Context, siteID string, olderThan time.Time) (ports.CleanedEvidence, error) {
	var out ports.CleanedEvidence
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `DELETE FROM violations WHERE site_id=$1 AND ($2::timestamptz IS NULL OR created_at < $2)
			RETURNING snapshot_path, event_id, event_occurred_at`, siteID, nullTimeArg(olderThan))
		if err != nil {
			return err
		}
		type ev struct {
			id string
			at time.Time
		}
		var events []ev
		for rows.Next() {
			var snapshot string
			var eventID sql.NullString
			var occurred sql.NullTime
			if err := rows.Scan(&snapshot, &eventID, &occurred); err != nil {
				rows.Close()
				return err
			}
			out.Violations++
			out.Files = append(out.Files, evidenceFiles(snapshot)...)
			if eventID.Valid && occurred.Valid {
				events = append(events, ev{eventID.String, occurred.Time})
			}
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			return err
		}
		rows.Close()
		for _, e := range events {
			res, err := tx.ExecContext(ctx, `DELETE FROM events WHERE site_id=$1 AND event_id=$2 AND occurred_at=$3`, siteID, e.id, e.at)
			if err != nil {
				return err
			}
			n, _ := res.RowsAffected()
			out.Events += int(n)
		}
		return d.dropOrphanIncidents(ctx, tx, siteID, &out)
	})
	return out, err
}

// dropOrphanIncidents deletes the site's incidents that no violation points at any more, and
// remembers their combined clip. Sightings go with them (ON DELETE CASCADE).
func (d *DB) dropOrphanIncidents(ctx context.Context, tx *sql.Tx, siteID string, out *ports.CleanedEvidence) error {
	// A database provisioned before migration 00026 has no DELETE right on incidents. Skip them then
	// (they stay as small rows) instead of failing the whole clean.
	var allowed bool
	if err := tx.QueryRowContext(ctx, `SELECT has_table_privilege(current_user, 'incidents', 'DELETE')`).Scan(&allowed); err != nil || !allowed {
		return nil
	}
	rows, err := tx.QueryContext(ctx, `DELETE FROM incidents i WHERE i.site_id=$1
		AND NOT EXISTS (SELECT 1 FROM violations v WHERE v.site_id=i.site_id AND v.incident_id=i.id)
		RETURNING i.clip_path`, siteID)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var clip string
		if err := rows.Scan(&clip); err != nil {
			return err
		}
		out.Incidents++
		if clip != "" {
			out.Files = append(out.Files, clip)
		}
	}
	return rows.Err()
}

func nullTimeArg(t time.Time) interface{} {
	if t.IsZero() {
		return nil
	}
	return t
}
