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

func (d *DB) CameraExists(ctx context.Context, siteID, cameraID string) (bool, error) {
	var exists bool
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM cameras WHERE site_id=$1 AND camera_id=$2)`, siteID, cameraID).Scan(&exists)
	})
	return exists, err
}

func (d *DB) GetZone(ctx context.Context, siteID, cameraID, riskType string) ([]byte, string, bool, error) {
	var raw []byte
	var zoneID string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx,
			`SELECT zone_id, polygon_geojson::text FROM zones WHERE site_id=$1 AND camera_id=$2 AND risk_type=$3 ORDER BY created_at DESC LIMIT 1`,
			siteID, cameraID, riskType).Scan(&zoneID, &raw)
	})
	if err == sql.ErrNoRows {
		return nil, "", false, nil
	}
	if err != nil {
		return nil, "", false, err
	}
	return raw, zoneID, true, nil
}

func (d *DB) SaveZone(ctx context.Context, siteID, zoneID, cameraID, riskType string, geojson []byte) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, e := tx.ExecContext(ctx, `
				INSERT INTO zones (site_id, zone_id, camera_id, name, polygon_geojson, risk_type)
				VALUES ($1,$2,$3,'Restricted zone',$4::jsonb,$5)
				ON CONFLICT (site_id, zone_id) DO UPDATE SET polygon_geojson=EXCLUDED.polygon_geojson`,
			siteID, zoneID, cameraID, string(geojson), riskType)
		return e
	})
}

func (d *DB) DeleteZone(ctx context.Context, siteID, cameraID, riskType string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, e := tx.ExecContext(ctx, `DELETE FROM zones WHERE site_id=$1 AND camera_id=$2 AND risk_type=$3`, siteID, cameraID, riskType)
		return e
	})
}

func (d *DB) DeleteNVR(ctx context.Context, siteID, nvrID string) (int, int64, error) {
	var inUse int
	var deleted int64
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := tx.QueryRow(`SELECT count(*) FROM cameras WHERE site_id=$1 AND nvr_id=$2`, siteID, nvrID).Scan(&inUse); err != nil {
			return err
		}
		if inUse > 0 {
			return nil
		}
		res, err := tx.Exec(`DELETE FROM nvrs WHERE site_id=$1 AND nvr_id=$2`, siteID, nvrID)
		if err != nil {
			return err
		}
		deleted, _ = res.RowsAffected()
		return nil
	})
	return inUse, deleted, err
}

func (d *DB) CameraStreamURL(ctx context.Context, siteID, cameraID string) (string, error) {
	var raw string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `SELECT rtsp_sub_url FROM cameras WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID).Scan(&raw)
	})
	return raw, notFound(err)
}

func (d *DB) SetInferenceDesired(ctx context.Context, siteID, cameraID string, desired bool) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `UPDATE cameras SET inference_desired=$3 WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID, desired)
		return err
	})
}

func (d *DB) ListDesiredCameras(ctx context.Context, siteID string) ([]string, error) {
	var out []string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT camera_id FROM cameras WHERE site_id=$1 AND inference_desired ORDER BY camera_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id string
			if err := rows.Scan(&id); err != nil {
				return err
			}
			out = append(out, id)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) CameraUptime(ctx context.Context, siteID string) ([]ports.CameraUptimeRow, error) {
	var out []ports.CameraUptimeRow
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT c.camera_id, c.name,
				(SELECT ch.online FROM camera_health ch WHERE ch.site_id = c.site_id AND ch.camera_id = c.camera_id AND ch.last_heartbeat_at > NOW() - INTERVAL '60 seconds' LIMIT 1) as is_online
				FROM cameras c WHERE c.site_id = $1 ORDER BY c.camera_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var r ports.CameraUptimeRow
			var on sql.NullBool
			if err := rows.Scan(&r.CameraID, &r.Name, &on); err == nil {
				if on.Valid {
					v := on.Bool
					r.Online = &v
				}
				out = append(out, r)
			}
		}
		return nil
	})
	return out, err
}
