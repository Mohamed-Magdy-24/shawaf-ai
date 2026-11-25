package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.CameraAdminStore = (*DB)(nil)

func (d *DB) ListCameraHealth(ctx context.Context, siteID string) ([]ports.CameraHealthRow, error) {
	var out []ports.CameraHealthRow
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `
		SELECT c.camera_id, c.site_id, c.name, c.rtsp_sub_url, c.status, COALESCE(c.fps_target, 0),
		       COALESCE(h.online, false) AS online,
		       COALESCE(h.fps_decoded, 0.0) AS fps_decoded,
		       h.last_heartbeat_at
		FROM cameras c
		LEFT JOIN camera_health h ON c.site_id = h.site_id AND c.camera_id = h.camera_id
		WHERE c.site_id = $1
		ORDER BY c.name`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var r ports.CameraHealthRow
			var rtsp string
			if err := rows.Scan(&r.CameraID, &r.SiteID, &r.Name, &rtsp, &r.Status, &r.FPSTarget, &r.Online, &r.FPSDecoded, &r.LastHeartbeat); err != nil {
				return err
			}
			out = append(out, r)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) CameraHeartbeat(ctx context.Context, siteID, cameraID string) (ports.CameraBeat, bool) {
	var b ports.CameraBeat
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT online,fps_decoded,last_heartbeat_at FROM camera_health WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID).Scan(&b.Online, &b.FPS, &b.LastHeartbeat)
	})
	return b, err == nil
}

func (d *DB) DeleteCamera(ctx context.Context, siteID, cameraID string) (int64, error) {
	var removed int64
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, e := tx.ExecContext(ctx, `DELETE FROM cameras WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID)
		if e != nil {
			return e
		}
		removed, _ = res.RowsAffected()
		return nil
	})
	return removed, err
}

func (d *DB) UpdateCamera(ctx context.Context, siteID, cameraID string, name *string, fpsTarget *int, encryptedURL *string) (int64, error) {
	var found int64
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, e := tx.ExecContext(ctx, `UPDATE cameras SET
			name = COALESCE($3, name),
			fps_target = COALESCE($4, fps_target),
			rtsp_sub_url = COALESCE($5, rtsp_sub_url)
			WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID, name, fpsTarget, encryptedURL)
		if e != nil {
			return e
		}
		found, _ = res.RowsAffected()
		return nil
	})
	return found, err
}
