package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.HeartbeatUptimeStore = (*DB)(nil)

func (d *DB) CameraHeartbeatUptime(ctx context.Context, siteID string, from, to time.Time) ([]ports.CameraHeartbeatUptime, error) {
	var out []ports.CameraHeartbeatUptime
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT camera_id, min(bucket), count(*) FILTER (WHERE bucket >= $2 AND bucket < $3)
			FROM camera_heartbeats WHERE site_id=$1 GROUP BY camera_id ORDER BY camera_id`, siteID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var u ports.CameraHeartbeatUptime
			if err := rows.Scan(&u.CameraID, &u.FirstBeat, &u.Present); err != nil {
				return err
			}
			start := from
			if u.FirstBeat.After(start) {
				start = u.FirstBeat
			}
			if to.After(start) {
				u.Expected = int(to.Sub(start)/ports.UptimeBucket) + 1
			}
			if u.Present > u.Expected {
				u.Expected = u.Present
			}
			out = append(out, u)
		}
		return rows.Err()
	})
	return out, err
}

// recordHeartbeatBucket marks the current 5-minute step of a camera as having a heartbeat.
func recordHeartbeatBucket(ctx context.Context, tx *sql.Tx, siteID, cameraID string) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO camera_heartbeats (site_id,camera_id,bucket) VALUES ($1,$2,to_timestamp(floor(extract(epoch FROM now())/300)*300))
		ON CONFLICT (site_id,camera_id,bucket) DO UPDATE SET beats=camera_heartbeats.beats+1`, siteID, cameraID)
	return err
}
