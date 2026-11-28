package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.IdentitySettingsStore = (*DB)(nil)

func (d *DB) GetIdentitySettings(ctx context.Context, siteID string) (ports.IdentitySettings, error) {
	st := ports.IdentitySettings{ReidWindowSec: ports.DefaultReidWindowSec, TrackHoldMs: ports.DefaultTrackHoldMs, IdTailSec: ports.DefaultIdTailSec, IncidentCapSec: ports.DefaultIncidentCapSec}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		e := tx.QueryRowContext(ctx, `SELECT face_matching, cross_camera_linking, reid_window_sec, track_hold_ms, id_tail_sec, incident_cap_sec, updated_by, updated_at FROM site_identity_settings WHERE site_id=$1`,
			siteID).Scan(&st.FaceMatching, &st.CrossCameraLinking, &st.ReidWindowSec, &st.TrackHoldMs, &st.IdTailSec, &st.IncidentCapSec, &st.UpdatedBy, &st.UpdatedAt)
		if e == sql.ErrNoRows {
			return nil
		}
		return e
	})
	return st, err
}

func (d *DB) SaveIdentitySettings(ctx context.Context, siteID string, s ports.IdentitySettings, updatedBy string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, e := tx.ExecContext(ctx, `INSERT INTO site_identity_settings (site_id, face_matching, cross_camera_linking, reid_window_sec, track_hold_ms, id_tail_sec, incident_cap_sec, updated_by, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,NOW())
			ON CONFLICT (site_id) DO UPDATE SET face_matching=$2, cross_camera_linking=$3, reid_window_sec=$4, track_hold_ms=$5, id_tail_sec=$6, incident_cap_sec=$7, updated_by=$8, updated_at=NOW()`,
			siteID, s.FaceMatching, s.CrossCameraLinking, s.ReidWindowSec, s.TrackHoldMs, s.IdTailSec, s.IncidentCapSec, updatedBy)
		return e
	})
}

func (d *DB) OperatorDisplayName(ctx context.Context, operatorID string) string {
	var name string
	_ = d.pool.QueryRowContext(ctx, `SELECT COALESCE(NULLIF(display_name,''), username) FROM operators WHERE id::text=$1`, operatorID).Scan(&name)
	return name
}
