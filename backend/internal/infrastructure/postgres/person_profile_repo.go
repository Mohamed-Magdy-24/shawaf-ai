package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.PersonProfileStore = (*DB)(nil)

func (d *DB) FindPerson(ctx context.Context, siteID, personID string) (ports.PersonBasics, bool) {
	var p ports.PersonBasics
	found := false
	_ = d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var fullName, dept, photoPath sql.NullString
		err := tx.QueryRowContext(ctx, "SELECT full_name, department, photo_rel_path FROM employees WHERE employee_id = $1 AND site_id = $2 LIMIT 1", personID, siteID).Scan(&fullName, &dept, &photoPath)
		if err == nil {
			found = true
			p = ports.PersonBasics{FullName: fullName.String, Department: dept.String, PhotoRelPath: photoPath.String}
		}
		return err
	})
	return p, found
}

func (d *DB) ListPersonViolations(ctx context.Context, siteID, personID string) []ports.PersonViolationRow {
	var out []ports.PersonViolationRow
	_ = d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		baseQuery := `SELECT
				v.id, v.created_at, v.site_id, COALESCE(s.name, v.site_id::text) as sname,
				v.camera_id, COALESCE(c.name, v.camera_id) as cname,
				v.type, v.status, v.snapshot_path,
				COALESCE(v.resolved_by, v.acknowledged_by, '') as updated_by,
				v.notes
			FROM violations v
			LEFT JOIN sites s ON v.site_id = s.id
			LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
			WHERE v.site_id = $1`
		var rows *sql.Rows
		var err error
		if personID == "unidentified" {
			rows, err = tx.QueryContext(ctx, baseQuery+` AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')
					ORDER BY v.created_at DESC LIMIT 200`, siteID)
		} else {
			rows, err = tx.QueryContext(ctx, baseQuery+` AND v.person_id = $2
					ORDER BY v.created_at DESC LIMIT 200`, siteID, personID)
		}
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var v ports.PersonViolationRow
			if err := rows.Scan(&v.ID, &v.CreatedAt, &v.SiteID, &v.SiteName, &v.CameraID, &v.CameraName, &v.Type, &v.Status, &v.SnapshotPath, &v.UpdatedBy, &v.Notes); err == nil {
				out = append(out, v)
			}
		}
		return nil
	})
	return out
}
