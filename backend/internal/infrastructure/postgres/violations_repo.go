package postgres

import (
	"context"
	"database/sql"
	"fmt"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.ViolationStore = (*DB)(nil)

func nullStr(n sql.NullString) *string {
	if !n.Valid {
		return nil
	}
	v := n.String
	return &v
}

func nullTime(n sql.NullTime) *time.Time {
	if !n.Valid {
		return nil
	}
	v := n.Time
	return &v
}

func (d *DB) FindViolation(ctx context.Context, siteID, violationID string) (ports.ViolationRecord, bool) {
	var v ports.ViolationRecord
	var pID, ackBy, resBy, visitID sql.NullString
	var ackAt, resAt sql.NullTime
	found := false
	_ = d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		err := tx.QueryRowContext(ctx, `SELECT v.id, v.person_id, v.camera_id, COALESCE(c.name, v.camera_id) as cam_name,
				v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
				v.type, v.snapshot_path, v.status, v.notes, v.created_at, v.updated_at,
				v.acknowledged_by, v.acknowledged_at, v.resolved_by, v.resolved_at,
				COALESCE(v.zone_id,''), COALESCE(v.zone_name,''), COALESCE(v.rule_text,''), COALESCE(emp.full_name,''), COALESCE(emp.department,''),
				COALESCE(v.role_name_snapshot,''), COALESCE(v.rule_code,''), COALESCE(v.identity_status,''), v.visit_id::text
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				LEFT JOIN employees emp ON emp.site_id = v.site_id AND emp.employee_id = v.person_id
				WHERE v.id = $1`, violationID).Scan(
			&v.ID, &pID, &v.CameraID, &v.CameraName, &v.SiteID, &v.SiteName,
			&v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
			&v.CreatedAt, &v.UpdatedAt, &ackBy, &ackAt, &resBy, &resAt,
			&v.ZoneID, &v.ZoneName, &v.RuleText, &v.PersonName, &v.Department,
			&v.RoleName, &v.RuleCode, &v.IdentityStatus, &visitID)
		if err == nil {
			found = true
		}
		return err
	})
	v.PersonID, v.AcknowledgedBy, v.ResolvedBy = nullStr(pID), nullStr(ackBy), nullStr(resBy)
	v.AcknowledgedAt, v.ResolvedAt = nullTime(ackAt), nullTime(resAt)
	v.VisitID = nullStr(visitID)
	return v, found
}

func (d *DB) TransitionViolation(ctx context.Context, siteID, violationID, newStatus, notes, actor string, now time.Time) (ports.ViolationRecord, error) {
	var out ports.ViolationRecord
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var camID, vType, snapPath, currStatus, currNotes string
		var pID, ackBy, resBy sql.NullString
		var ackAt, resAt sql.NullTime
		var cAt, uAt time.Time
		if err := tx.QueryRowContext(ctx, `SELECT person_id, camera_id, type, snapshot_path, status, notes,
				created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at
				FROM violations WHERE id = $1`, violationID).Scan(&pID, &camID, &vType, &snapPath, &currStatus, &currNotes, &cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt); err != nil {
			return err
		}
		// Lock both records in the same order as event-originated actions.
		// The event link includes occurred_at because events are partitioned.
		var eventID sql.NullString
		var eventAt sql.NullTime
		if err := tx.QueryRowContext(ctx, `SELECT event_id, event_occurred_at FROM violations WHERE id=$1`, violationID).Scan(&eventID, &eventAt); err != nil {
			return err
		}
		targetState := domain.EventState(newStatus)
		if newStatus == "FALSE_POSITIVE" {
			targetState = domain.StateDismissed
		}
		if eventID.Valid && eventAt.Valid {
			var event domain.Event
			if err := tx.QueryRowContext(ctx, `SELECT state FROM events WHERE site_id=$1 AND event_id=$2 AND occurred_at=$3 FOR UPDATE`, siteID, eventID.String, eventAt.Time).Scan(&event.State); err != nil {
				return err
			}
			if err := event.TransitionTo(targetState, notes); err != nil {
				return err
			}
		}
		if err := tx.QueryRowContext(ctx, `SELECT status, notes FROM violations WHERE id=$1 FOR UPDATE`, violationID).Scan(&currStatus, &currNotes); err != nil {
			return err
		}
		currentState := domain.EventState(currStatus)
		if currStatus == "FALSE_POSITIVE" {
			currentState = domain.StateDismissed
		}
		current := domain.Event{State: currentState}
		if err := current.TransitionTo(targetState, notes); err != nil {
			return err
		}
		merged := currNotes
		if notes != "" {
			if merged != "" {
				merged += " | " + notes
			} else {
				merged = notes
			}
		}
		switch newStatus {
		case "ACKNOWLEDGED":
			if _, err := tx.ExecContext(ctx, `UPDATE violations SET status = 'ACKNOWLEDGED', acknowledged_by = $1, acknowledged_at = $2, notes = $3, updated_at = $4 WHERE id = $5`, actor, now, merged, now, violationID); err != nil {
				return err
			}
			ackBy = sql.NullString{String: actor, Valid: true}
			ackAt = sql.NullTime{Time: now, Valid: true}
		case "RESOLVED":
			if _, err := tx.ExecContext(ctx, `UPDATE violations SET status = 'RESOLVED', resolved_by = $1, resolved_at = $2, notes = $3, updated_at = $4 WHERE id = $5`, actor, now, merged, now, violationID); err != nil {
				return err
			}
			resBy = sql.NullString{String: actor, Valid: true}
			resAt = sql.NullTime{Time: now, Valid: true}
		default:
			if _, err := tx.ExecContext(ctx, `UPDATE violations SET status = $1, notes = $2, updated_at = $3 WHERE id = $4`, newStatus, merged, now, violationID); err != nil {
				return err
			}
		}
		if eventID.Valid && eventAt.Valid {
			if _, err := tx.ExecContext(ctx, `UPDATE events SET state=$1, dismissed_reason=$2 WHERE site_id=$3 AND event_id=$4 AND occurred_at=$5`, string(targetState), notes, siteID, eventID.String, eventAt.Time); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO incident_actions (event_id,site_id,user_id,action_type,note) VALUES ($1,$2,$3,$4,$5)`, eventID.String, siteID, actor, string(targetState), notes); err != nil {
				return err
			}
		}
		out = ports.ViolationRecord{ID: violationID, CameraID: camID, SiteID: siteID, Type: vType, SnapshotPath: snapPath,
			Status: newStatus, Notes: merged, CreatedAt: cAt, UpdatedAt: now,
			PersonID: nullStr(pID), AcknowledgedBy: nullStr(ackBy), ResolvedBy: nullStr(resBy),
			AcknowledgedAt: nullTime(ackAt), ResolvedAt: nullTime(resAt)}
		return nil
	})
	return out, err
}

func (d *DB) ListViolations(ctx context.Context, siteID string, f ports.ViolationFilter) ([]ports.ViolationRecord, error) {
	out := []ports.ViolationRecord{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		query := `SELECT v.id, v.person_id, v.camera_id, COALESCE(c.name, v.camera_id) as cam_name,
				v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
				v.type, v.snapshot_path, v.status, v.notes, v.created_at, v.updated_at,
				v.acknowledged_by, v.acknowledged_at, v.resolved_by, v.resolved_at, v.incident_id::text,
				COALESCE(v.zone_id,''), COALESCE(v.zone_name,''), COALESCE(v.rule_text,''), COALESCE(emp.full_name,''), COALESCE(emp.department,''),
				COALESCE(v.role_name_snapshot,''), COALESCE(v.rule_code,''), COALESCE(v.identity_status,''), v.visit_id::text
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				LEFT JOIN employees emp ON emp.site_id = v.site_id AND emp.employee_id = v.person_id
				WHERE v.site_id = $1`
		args := []interface{}{siteID}
		argIdx := 2
		if f.Status != "" && f.Status != "ALL" {
			query += fmt.Sprintf(" AND UPPER(v.status) = UPPER($%d)", argIdx)
			args = append(args, f.Status)
			argIdx++
		}
		if f.Type != "" && f.Type != "ALL" {
			query += fmt.Sprintf(" AND v.type = $%d", argIdx)
			args = append(args, f.Type)
			argIdx++
		}
		if f.CameraID != "" {
			query += fmt.Sprintf(" AND v.camera_id = $%d", argIdx)
			args = append(args, f.CameraID)
			argIdx++
		}
		if f.PersonID != "" {
			if f.PersonID == "unidentified" {
				query += " AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')"
			} else {
				query += fmt.Sprintf(" AND v.person_id = $%d", argIdx)
				args = append(args, f.PersonID)
				argIdx++
			}
		}
		if !f.DayStart.IsZero() {
			query += fmt.Sprintf(" AND v.created_at >= $%d AND v.created_at < $%d", argIdx, argIdx+1)
			args = append(args, f.DayStart, f.DayEnd)
		}
		query += " ORDER BY v.created_at DESC LIMIT 500"
		rows, err := tx.QueryContext(ctx, query, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var v ports.ViolationRecord
			var pID, ackBy, resBy, incID, visitID sql.NullString
			var ackAt, resAt sql.NullTime
			if err := rows.Scan(&v.ID, &pID, &v.CameraID, &v.CameraName, &v.SiteID, &v.SiteName,
				&v.Type, &v.SnapshotPath, &v.Status, &v.Notes, &v.CreatedAt, &v.UpdatedAt,
				&ackBy, &ackAt, &resBy, &resAt, &incID,
				&v.ZoneID, &v.ZoneName, &v.RuleText, &v.PersonName, &v.Department,
				&v.RoleName, &v.RuleCode, &v.IdentityStatus, &visitID); err != nil {
				continue
			}
			v.PersonID, v.AcknowledgedBy, v.ResolvedBy, v.IncidentID = nullStr(pID), nullStr(ackBy), nullStr(resBy), nullStr(incID)
			v.VisitID = nullStr(visitID)
			v.AcknowledgedAt, v.ResolvedAt = nullTime(ackAt), nullTime(resAt)
			out = append(out, v)
		}
		return nil
	})
	return out, err
}

func (d *DB) CreateViolation(ctx context.Context, v ports.NewViolation) error {
	return d.WithSiteTx(ctx, v.SiteID, func(tx *sql.Tx) error {
		var cameraExists bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM cameras WHERE site_id = $1 AND camera_id = $2)`, v.SiteID, v.CameraID).Scan(&cameraExists); err != nil {
			return err
		}
		if !cameraExists {
			return ports.ErrUnknownCamera
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO violations
			(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`, v.ID, v.PersonID, v.CameraID, v.SiteID, v.Type, v.SnapshotPath, v.Status, v.Notes, v.CreatedAt, v.CreatedAt)
		return err
	})
}

func (d *DB) ViolationSnapshotPath(ctx context.Context, siteID, violationID string) (string, error) {
	var path string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT snapshot_path FROM violations WHERE id=$1 AND site_id=$2`, violationID, siteID).Scan(&path)
	})
	return path, notFound(err)
}

func (d *DB) OpenViolationPersonIDs(ctx context.Context, siteID string) (map[string]bool, error) {
	out := map[string]bool{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT DISTINCT person_id FROM violations
				WHERE site_id = $1 AND person_id IS NOT NULL AND person_id <> '' AND UPPER(status) IN ('NEW','ACKNOWLEDGED')`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id string
			if err := rows.Scan(&id); err != nil {
				return err
			}
			out[id] = true
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) ScanViolations(ctx context.Context, siteID string, fn func(ports.ViolationRecord)) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT id, person_id, camera_id, site_id, type, snapshot_path, status, notes,
				created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at
				FROM violations WHERE site_id = $1 ORDER BY created_at DESC`, siteID)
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
				continue
			}
			v.PersonID, v.AcknowledgedBy, v.ResolvedBy = nullStr(pID), nullStr(ackBy), nullStr(resBy)
			v.AcknowledgedAt, v.ResolvedAt = nullTime(ackAt), nullTime(resAt)
			fn(v)
		}
		return nil
	})
}

func (d *DB) ExportViolations(ctx context.Context, siteID string, f ports.ViolationExportFilter) ([]ports.ViolationExportRow, error) {
	var out []ports.ViolationExportRow
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		query := `SELECT v.id, COALESCE(v.person_id, 'unidentified') as pid, v.created_at, v.camera_id,
					COALESCE(c.name, v.camera_id) as cam_name, v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
					v.type, v.snapshot_path, v.status, COALESCE(v.resolved_by, v.acknowledged_by, '') as updated_by, v.notes,
				COALESCE(v.zone_name,''), COALESCE(v.rule_text,''), COALESCE(emp.full_name,''), COALESCE(emp.department,'')
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				LEFT JOIN employees emp ON emp.site_id = v.site_id AND emp.employee_id = v.person_id
				WHERE v.site_id = $1`
		args := []interface{}{siteID}
		argIdx := 2
		if f.StartDate != "" {
			query += fmt.Sprintf(" AND v.created_at >= $%d", argIdx)
			args = append(args, f.StartDate)
			argIdx++
		}
		if f.EndDate != "" {
			query += fmt.Sprintf(" AND v.created_at <= $%d", argIdx)
			args = append(args, f.EndDate)
			argIdx++
		}
		if f.CameraID != "" {
			query += fmt.Sprintf(" AND v.camera_id = $%d", argIdx)
			args = append(args, f.CameraID)
			argIdx++
		}
		if f.Type != "" && f.Type != "ALL" {
			query += fmt.Sprintf(" AND v.type = $%d", argIdx)
			args = append(args, f.Type)
			argIdx++
		}
		if f.Status != "" && f.Status != "ALL" {
			query += fmt.Sprintf(" AND UPPER(v.status) = UPPER($%d)", argIdx)
			args = append(args, f.Status)
			argIdx++
		}
		if f.PersonID != "" {
			if f.PersonID == "unidentified" {
				query += " AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')"
			} else {
				query += fmt.Sprintf(" AND v.person_id = $%d", argIdx)
				args = append(args, f.PersonID)
			}
		}
		query += " ORDER BY v.created_at DESC LIMIT 5000"
		rows, err := tx.QueryContext(ctx, query, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var x ports.ViolationExportRow
			if err := rows.Scan(&x.ID, &x.PersonID, &x.CreatedAt, &x.CameraID, &x.CameraName, &x.SiteID, &x.SiteName,
				&x.Type, &x.SnapshotPath, &x.Status, &x.UpdatedBy, &x.Notes,
				&x.ZoneName, &x.RuleText, &x.PersonName, &x.Department); err == nil {
				out = append(out, x)
			}
		}
		return rows.Err()
	})
	return out, err
}
