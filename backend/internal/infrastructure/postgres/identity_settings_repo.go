package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.IdentitySettingsStore = (*DB)(nil)

func (d *DB) GetIdentitySettings(ctx context.Context, siteID string) (ports.IdentitySettings, error) {
	var st ports.IdentitySettings
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		e := tx.QueryRowContext(ctx, `SELECT face_matching, cross_camera_linking, updated_by, updated_at FROM site_identity_settings WHERE site_id=$1`,
			siteID).Scan(&st.FaceMatching, &st.CrossCameraLinking, &st.UpdatedBy, &st.UpdatedAt)
		if e == sql.ErrNoRows {
			return nil
		}
		return e
	})
	return st, err
}

func (d *DB) SaveIdentitySettings(ctx context.Context, siteID string, faceMatching, crossCamera bool, updatedBy string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, e := tx.ExecContext(ctx, `INSERT INTO site_identity_settings (site_id, face_matching, cross_camera_linking, updated_by, updated_at)
			VALUES ($1,$2,$3,$4,NOW())
			ON CONFLICT (site_id) DO UPDATE SET face_matching=$2, cross_camera_linking=$3, updated_by=$4, updated_at=NOW()`,
			siteID, faceMatching, crossCamera, updatedBy)
		return e
	})
}

func (d *DB) OperatorDisplayName(ctx context.Context, operatorID string) string {
	var name string
	_ = d.pool.QueryRowContext(ctx, `SELECT COALESCE(NULLIF(display_name,''), username) FROM operators WHERE id::text=$1`, operatorID).Scan(&name)
	return name
}
