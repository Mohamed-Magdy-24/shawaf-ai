package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

var _ ports.IncidentStore = (*DB)(nil)

func (d *DB) StoreIncident(ctx context.Context, siteID string, in ports.IncidentInput) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		// A name is only kept for an active employee of this site while face matching is on.
		var emp sql.NullString
		if in.EmployeeID != nil && *in.EmployeeID != "" {
			var id string
			err := tx.QueryRow(`SELECT e.employee_id FROM employees e JOIN site_identity_settings s ON s.site_id=e.site_id AND s.face_matching
				WHERE e.site_id=$1 AND e.employee_id=$2 AND e.is_active`, siteID, *in.EmployeeID).Scan(&id)
			if err == nil {
				emp = sql.NullString{String: id, Valid: true}
			} else if err != sql.ErrNoRows {
				return err
			}
		}
		var photo []byte
		if emp.Valid {
			photo = in.IdentityPhotoSealed // a photo is only kept together with a verified employee
		}
		var identAt sql.NullTime
		if in.IdentifiedAt != nil && emp.Valid {
			identAt = sql.NullTime{Time: *in.IdentifiedAt, Valid: true}
		}
		// Only cameras that belong to this site are kept.
		rows, err := tx.Query(`SELECT camera_id FROM cameras WHERE site_id=$1 AND camera_id = ANY($2)`, siteID, pq.Array(in.Cameras))
		if err != nil {
			return err
		}
		valid := map[string]bool{}
		for rows.Next() {
			var c string
			_ = rows.Scan(&c)
			valid[c] = true
		}
		rows.Close()
		var cams []string
		for _, c := range in.Cameras {
			if valid[c] {
				cams = append(cams, c)
			}
		}
		if len(cams) == 0 {
			return nil
		}
		res, err := tx.Exec(`INSERT INTO incidents (id, site_id, employee_id, match_score, started_at, identified_at, ended_at, end_reason, cameras, clip_path, identity_photo_sealed)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) ON CONFLICT (id) DO NOTHING`,
			in.ID, siteID, emp, float32(in.MatchScore), in.StartedAt, identAt, in.EndedAt, in.EndReason, pq.Array(cams), in.ClipPath, photo)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return nil
		}
		for _, sg := range in.Sightings {
			if valid[sg.CameraID] {
				if _, err := tx.Exec(`INSERT INTO incident_sightings (incident_id, site_id, camera_id, first_seen, last_seen) VALUES ($1,$2,$3,$4,$5)`,
					in.ID, siteID, sg.CameraID, sg.FirstSeen, sg.LastSeen); err != nil {
					return err
				}
			}
		}
		// Link the violations raised on these cameras during the incident, and carry the lead to them.
		_, err = tx.Exec(`UPDATE violations SET incident_id=$1, person_id = COALESCE(person_id, $2)
			WHERE site_id=$3 AND camera_id = ANY($4) AND incident_id IS NULL AND created_at BETWEEN $5 AND $6`,
			in.ID, emp, siteID, pq.Array(cams), in.StartedAt.Add(-5*time.Second), in.EndedAt.Add(5*time.Second))
		return err
	})
}

func (d *DB) ListIncidents(ctx context.Context, siteID string) ([]ports.IncidentSummary, error) {
	out := []ports.IncidentSummary{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rs, e := tx.Query(`SELECT i.id::text, i.employee_id, e.full_name, e.department, i.match_score, i.started_at, i.identified_at, i.ended_at, i.end_reason, i.cameras, i.clip_path <> '', i.identity_photo_sealed IS NOT NULL
			FROM incidents i LEFT JOIN employees e ON e.site_id=i.site_id AND e.employee_id=i.employee_id WHERE i.site_id=$1 ORDER BY i.started_at DESC LIMIT 100`, siteID)
		if e != nil {
			return e
		}
		defer rs.Close()
		for rs.Next() {
			var v ports.IncidentSummary
			var cams pq.StringArray
			if e := rs.Scan(&v.ID, &v.EmployeeID, &v.EmployeeName, &v.Department, &v.MatchScore, &v.StartedAt, &v.IdentifiedAt, &v.EndedAt, &v.EndReason, &cams, &v.HasClip, &v.HasIdentityPhoto); e != nil {
				return e
			}
			v.Cameras = cams
			out = append(out, v)
		}
		return rs.Err()
	})
	return out, err
}

func (d *DB) GetIncident(ctx context.Context, siteID, id string) (ports.IncidentDetail, error) {
	var v ports.IncidentDetail
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var clip string
		var cams pq.StringArray
		e := tx.QueryRow(`SELECT i.id::text, i.employee_id, e.full_name, e.department, i.match_score, i.started_at, i.identified_at, i.ended_at, i.end_reason, i.cameras, i.clip_path, i.identity_photo_sealed IS NOT NULL, COALESCE(st.name,'')
			FROM incidents i LEFT JOIN employees e ON e.site_id=i.site_id AND e.employee_id=i.employee_id LEFT JOIN sites st ON st.id=i.site_id WHERE i.site_id=$1 AND i.id=$2`, siteID, id).
			Scan(&v.ID, &v.EmployeeID, &v.EmployeeName, &v.Department, &v.MatchScore, &v.StartedAt, &v.IdentifiedAt, &v.EndedAt, &v.EndReason, &cams, &clip, &v.HasIdentityPhoto, &v.SiteName)
		if e != nil {
			return e
		}
		v.Cameras, v.HasClip = cams, clip != ""
		rs, e := tx.Query(`SELECT s.camera_id, COALESCE(c.name, s.camera_id), s.first_seen, s.last_seen FROM incident_sightings s
			LEFT JOIN cameras c ON c.site_id=s.site_id AND c.camera_id=s.camera_id WHERE s.incident_id=$1 AND s.site_id=$2 ORDER BY s.first_seen`, id, siteID)
		if e != nil {
			return e
		}
		for rs.Next() {
			var st ports.IncidentStop
			_ = rs.Scan(&st.CameraID, &st.CameraName, &st.FirstSeen, &st.LastSeen)
			v.Journey = append(v.Journey, st)
		}
		rs.Close()
		vs, e := tx.Query(`SELECT id::text, type, camera_id, created_at FROM violations WHERE site_id=$1 AND incident_id=$2 ORDER BY created_at`, siteID, id)
		if e != nil {
			return e
		}
		defer vs.Close()
		for vs.Next() {
			var x ports.IncidentViolation
			_ = vs.Scan(&x.ID, &x.Type, &x.CameraID, &x.CreatedAt)
			v.Violations = append(v.Violations, x)
		}
		return nil
	})
	if err == sql.ErrNoRows {
		return v, ports.ErrNotFound
	}
	return v, err
}

func (d *DB) IncidentClipPath(ctx context.Context, siteID, id string) (string, error) {
	var clip string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRow(`SELECT clip_path FROM incidents WHERE site_id=$1 AND id=$2`, siteID, id).Scan(&clip)
	})
	return clip, err
}

func (d *DB) UpdateIdentity(ctx context.Context, siteID, id, employeeID string, identifiedAt time.Time, matchScore float64, photoSealed []byte) (bool, error) {
	changed := false
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var emp string
		err := tx.QueryRow(`SELECT e.employee_id FROM employees e JOIN site_identity_settings s ON s.site_id=e.site_id AND s.face_matching
			WHERE e.site_id=$1 AND e.employee_id=$2 AND e.is_active`, siteID, employeeID).Scan(&emp)
		if err == sql.ErrNoRows {
			return nil
		}
		if err != nil {
			return err
		}
		res, err := tx.Exec(`UPDATE incidents SET employee_id=$3, identified_at=$4, match_score=$5, identity_photo_sealed=$6
			WHERE site_id=$1 AND id=$2 AND employee_id IS NULL`, siteID, id, emp, identifiedAt, float32(matchScore), photoSealed)
		if err != nil {
			return err
		}
		n, _ := res.RowsAffected()
		if n == 0 {
			return nil
		}
		changed = true
		_, err = tx.Exec(`UPDATE violations SET person_id=$3 WHERE site_id=$1 AND incident_id=$2 AND person_id IS NULL`, siteID, id, emp)
		return err
	})
	return changed, err
}

func (d *DB) IdentityPhotoSealed(ctx context.Context, siteID, id string) ([]byte, error) {
	var b []byte
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRow(`SELECT identity_photo_sealed FROM incidents WHERE site_id=$1 AND id=$2`, siteID, id).Scan(&b)
	})
	if err == sql.ErrNoRows {
		return nil, nil
	}
	return b, err
}
