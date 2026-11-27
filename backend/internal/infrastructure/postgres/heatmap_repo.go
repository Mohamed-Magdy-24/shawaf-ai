package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.HeatmapStore = (*DB)(nil)

func (d *DB) RecordHeat(ctx context.Context, siteID, cameraID string, bucket time.Time, cells []ports.HeatCell) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRow(`SELECT 1 FROM cameras WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		if dup, err := batchSeen(tx, siteID, ports.BatchIDFrom(ctx)); err != nil || dup {
			return err
		}
		for _, c := range cells {
			if _, err := tx.Exec(`INSERT INTO camera_heat (site_id, camera_id, bucket, gx, gy, hits) VALUES ($1,$2,$3,$4,$5,$6)
				ON CONFLICT (site_id, camera_id, bucket, gx, gy) DO UPDATE SET hits = camera_heat.hits + EXCLUDED.hits`,
				siteID, cameraID, bucket, c.X, c.Y, c.Hits); err != nil {
				return err
			}
		}
		return nil
	})
}

func (d *DB) Heatmap(ctx context.Context, siteID, cameraID string, from, to time.Time) ([]ports.HeatCell, error) {
	var out []ports.HeatCell
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT gx, gy, SUM(hits) FROM camera_heat WHERE site_id=$1 AND camera_id=$2 AND bucket >= $3 AND bucket < $4
			GROUP BY gx, gy ORDER BY gy, gx`, siteID, cameraID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var c ports.HeatCell
			if err := rows.Scan(&c.X, &c.Y, &c.Hits); err != nil {
				return err
			}
			out = append(out, c)
		}
		return rows.Err()
	})
	return out, err
}
