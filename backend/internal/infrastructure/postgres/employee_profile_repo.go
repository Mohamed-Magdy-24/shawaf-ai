package postgres

import (
	"context"
	"database/sql"
	"fmt"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.EmployeeProfileStore = (*DB)(nil)

func auditTx(tx *sql.Tx, siteID, empID, action, actor, detail string) error {
	_, err := tx.Exec(`INSERT INTO employee_audit (site_id, employee_id, action, actor, detail) VALUES ($1,$2,$3,$4,$5)`,
		siteID, empID, action, actor, detail)
	return err
}

func notFound(err error) error {
	if err == sql.ErrNoRows {
		return ports.ErrNotFound
	}
	return err
}

func (d *DB) GetEmployeeProfile(ctx context.Context, siteID, empID string, violationLimit int, withAudit bool) (ports.EmployeeProfileRecord, error) {
	var out ports.EmployeeProfileRecord
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := tx.QueryRow(`SELECT full_name, department, source_type, is_active, created_at FROM employees WHERE site_id=$1 AND employee_id=$2`,
			siteID, empID).Scan(&out.FullName, &out.Department, &out.SourceType, &out.IsActive, &out.CreatedAt); err != nil {
			return err
		}
		rows, err := tx.Query(`SELECT id, mime_type, byte_size, COALESCE((quality->>'width')::int,0), COALESCE((quality->>'height')::int,0), created_at
			FROM employee_photos WHERE site_id=$1 AND employee_id=$2 ORDER BY created_at`, siteID, empID)
		if err != nil {
			return err
		}
		for rows.Next() {
			var p ports.EmployeePhotoMeta
			if err := rows.Scan(&p.ID, &p.MimeType, &p.ByteSize, &p.Width, &p.Height, &p.CreatedAt); err != nil {
				rows.Close()
				return err
			}
			out.Photos = append(out.Photos, p)
		}
		rows.Close()
		vr, err := tx.Query(`SELECT v.id, v.type, v.camera_id, COALESCE(c.name, v.camera_id), v.status, v.created_at, v.snapshot_path <> '', v.incident_id::text
			FROM violations v LEFT JOIN cameras c ON c.site_id=v.site_id AND c.camera_id=v.camera_id
			WHERE v.site_id=$1 AND v.person_id=$2 ORDER BY v.created_at DESC LIMIT $3`, siteID, empID, violationLimit)
		if err != nil {
			return err
		}
		for vr.Next() {
			var v ports.EmployeeViolationRow
			if err := vr.Scan(&v.ID, &v.Type, &v.CameraID, &v.CameraName, &v.Status, &v.CreatedAt, &v.HasClip, &v.IncidentID); err != nil {
				vr.Close()
				return err
			}
			out.Violations = append(out.Violations, v)
		}
		vr.Close()
		if withAudit {
			ar, err := tx.Query(`SELECT action, actor, detail, at FROM employee_audit WHERE site_id=$1 AND employee_id=$2 ORDER BY at DESC LIMIT 50`, siteID, empID)
			if err != nil {
				return err
			}
			for ar.Next() {
				var a ports.EmployeeAuditRow
				if err := ar.Scan(&a.Action, &a.Actor, &a.Detail, &a.At); err != nil {
					ar.Close()
					return err
				}
				out.Audit = append(out.Audit, a)
			}
			ar.Close()
		}
		return nil
	})
	return out, notFound(err)
}

func (d *DB) AddEmployeePhotos(ctx context.Context, siteID, empID, actor string, maxPhotos int, items []ports.PhotoItem) ([]ports.PhotoOutcome, error) {
	results := make([]ports.PhotoOutcome, 0, len(items))
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		results = results[:0]
		var exists bool
		// FOR UPDATE serialises parallel uploads for one employee so the photo limit and the duplicate check cannot be raced.
		if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM employees WHERE site_id=$1 AND employee_id=$2 FOR UPDATE)`, siteID, empID).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			return sql.ErrNoRows
		}
		var count int
		if err := tx.QueryRow(`SELECT count(*) FROM employee_photos WHERE site_id=$1 AND employee_id=$2`, siteID, empID).Scan(&count); err != nil {
			return err
		}
		added := 0
		for _, it := range items {
			res := ports.PhotoOutcome{Name: it.Name}
			if count+added >= maxPhotos {
				res.Reason = fmt.Sprintf("limit of %d photos per employee reached", maxPhotos)
				results = append(results, res)
				continue
			}
			if it.PreReason != "" {
				res.Reason = it.PreReason
				results = append(results, res)
				continue
			}
			var dup bool
			if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM employee_photos WHERE site_id=$1 AND employee_id=$2 AND sha256=$3)`, siteID, empID, it.Hash).Scan(&dup); err != nil {
				return err
			}
			if dup {
				res.Reason = "this photo is already enrolled"
				results = append(results, res)
				continue
			}
			quality := fmt.Sprintf(`{"width":%d,"height":%d}`, it.Width, it.Height)
			if _, err := tx.Exec(`INSERT INTO employee_photos (id, site_id, employee_id, sealed, mime_type, sha256, byte_size, quality, created_by)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb,$9)`, it.ID, siteID, empID, it.Sealed, it.Mime, it.Hash, it.ByteSize, quality, actor); err != nil {
				return err
			}
			if err := auditTx(tx, siteID, empID, "PHOTO_ADDED", actor, it.ID); err != nil {
				return err
			}
			res.OK, res.ID = true, it.ID
			added++
			results = append(results, res)
		}
		return nil
	})
	return results, notFound(err)
}

func (d *DB) AddFirstEmployeePhoto(ctx context.Context, siteID, empID, actor string, it ports.PhotoItem) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if _, err := tx.Exec(`INSERT INTO employee_photos (id, site_id, employee_id, sealed, mime_type, sha256, byte_size, quality, created_by)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb,$9) ON CONFLICT DO NOTHING`, it.ID, siteID, empID, it.Sealed, it.Mime,
			it.Hash, it.ByteSize, fmt.Sprintf(`{"width":%d,"height":%d}`, it.Width, it.Height), actor); err != nil {
			return err
		}
		return auditTx(tx, siteID, empID, "PHOTO_ADDED", actor, it.ID)
	})
}

func (d *DB) UpdateEmployee(ctx context.Context, siteID, empID, fullName, department, actor string) error {
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.Exec(`UPDATE employees SET full_name=$3, department=$4 WHERE site_id=$1 AND employee_id=$2`, siteID, empID, fullName, department)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return sql.ErrNoRows
		}
		return auditTx(tx, siteID, empID, "EMPLOYEE_UPDATED", actor, "full_name,department")
	})
	return notFound(err)
}

func (d *DB) DeleteEmployee(ctx context.Context, siteID, empID, actor string) error {
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := auditTx(tx, siteID, empID, "EMPLOYEE_DELETED", actor, ""); err != nil {
			return err
		}
		res, err := tx.Exec(`DELETE FROM employees WHERE site_id=$1 AND employee_id=$2`, siteID, empID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return sql.ErrNoRows
		}
		return nil
	})
	return notFound(err)
}

func (d *DB) PhotoCounts(ctx context.Context, siteID string) (map[string]ports.EmployeePhotoCount, error) {
	found := map[string]ports.EmployeePhotoCount{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT employee_id, count(*), (array_agg(id ORDER BY created_at))[1]::text FROM employee_photos WHERE site_id=$1 GROUP BY employee_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id, first string
			var n int
			if err := rows.Scan(&id, &n, &first); err != nil {
				return err
			}
			found[id] = ports.EmployeePhotoCount{Count: n, FirstID: first}
		}
		return rows.Err()
	})
	return found, err
}

func (d *DB) OpenEmployeePhoto(ctx context.Context, siteID, empID, photoID, actor string, open func(sealed []byte) ([]byte, error)) ([]byte, string, error) {
	var plain []byte
	var mime string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var sealed []byte
		if err := tx.QueryRow(`SELECT sealed, mime_type FROM employee_photos WHERE id=$1 AND site_id=$2 AND employee_id=$3`,
			photoID, siteID, empID).Scan(&sealed, &mime); err != nil {
			return err
		}
		p, err := open(sealed)
		if err != nil {
			return err
		}
		plain = p
		return auditTx(tx, siteID, empID, "PHOTO_VIEWED", actor, photoID)
	})
	return plain, mime, notFound(err)
}

func (d *DB) DeleteEmployeePhoto(ctx context.Context, siteID, empID, photoID, actor string) error {
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.Exec(`DELETE FROM employee_photos WHERE id=$1 AND site_id=$2 AND employee_id=$3`, photoID, siteID, empID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return sql.ErrNoRows
		}
		return auditTx(tx, siteID, empID, "PHOTO_DELETED", actor, photoID)
	})
	return notFound(err)
}

func (d *DB) ActiveEmployeeName(ctx context.Context, siteID, empID string) string {
	var name string
	_ = d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT full_name FROM employees WHERE site_id=$1 AND employee_id=$2 AND is_active`, siteID, empID).Scan(&name)
	})
	return name
}

func (d *DB) EmployeeName(ctx context.Context, siteID, empID string) string {
	var name string
	_ = d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, "SELECT full_name FROM employees WHERE site_id = $1 AND employee_id = $2", siteID, empID).Scan(&name)
	})
	return name
}

func (d *DB) ListGalleryPhotos(ctx context.Context, siteID string) ([]ports.GalleryPhoto, error) {
	var out []ports.GalleryPhoto
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rs, e := tx.Query(`SELECT p.id::text, p.employee_id, p.sealed, p.embedding_sealed FROM employee_photos p
			JOIN employees e ON e.site_id=p.site_id AND e.employee_id=p.employee_id WHERE p.site_id=$1 AND e.is_active`, siteID)
		if e != nil {
			return e
		}
		defer rs.Close()
		for rs.Next() {
			var p ports.GalleryPhoto
			if rs.Scan(&p.ID, &p.EmployeeID, &p.Sealed, &p.Embedding) == nil {
				out = append(out, p)
			}
		}
		return rs.Err()
	})
	return out, err
}

func (d *DB) SaveEmbedding(ctx context.Context, siteID, photoID string, sealedEmbedding []byte) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, e := tx.Exec(`UPDATE employee_photos SET embedding_sealed=$1 WHERE site_id=$2 AND id=$3::uuid`, sealedEmbedding, siteID, photoID)
		return e
	})
}
