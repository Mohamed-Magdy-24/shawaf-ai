package postgres

import (
	"context"
	"database/sql"
	"encoding/json"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.AreaStore = (*DB)(nil)

func (d *DB) Area(ctx context.Context, siteID, cameraID, kind string) ([]ports.Point, error) {
	var raw []byte
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		e := tx.QueryRow(`SELECT points FROM camera_areas WHERE site_id=$1 AND camera_id=$2 AND kind=$3`, siteID, cameraID, kind).Scan(&raw)
		if e == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		return e
	})
	if err != nil {
		return nil, err
	}
	var arr [][2]float64
	if err := json.Unmarshal(raw, &arr); err != nil {
		return nil, err
	}
	out := make([]ports.Point, 0, len(arr))
	for _, p := range arr {
		out = append(out, ports.Point{X: p[0], Y: p[1]})
	}
	return out, nil
}

func (d *DB) SetArea(ctx context.Context, siteID, cameraID, kind string, pts []ports.Point) error {
	arr := make([][2]float64, 0, len(pts))
	for _, p := range pts {
		arr = append(arr, [2]float64{p.X, p.Y})
	}
	raw, err := json.Marshal(arr)
	if err != nil {
		return err
	}
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := cameraInSite(tx, siteID, cameraID); err != nil {
			return err
		}
		_, err := tx.Exec(`INSERT INTO camera_areas (site_id,camera_id,kind,points,updated_at) VALUES ($1,$2,$3,$4,now())
			ON CONFLICT (site_id,camera_id,kind) DO UPDATE SET points=EXCLUDED.points, updated_at=now()`, siteID, cameraID, kind, raw)
		return err
	})
}

func (d *DB) DeleteArea(ctx context.Context, siteID, cameraID, kind string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, err := tx.Exec(`DELETE FROM camera_areas WHERE site_id=$1 AND camera_id=$2 AND kind=$3`, siteID, cameraID, kind)
		return err
	})
}
