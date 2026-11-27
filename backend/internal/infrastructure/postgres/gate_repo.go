package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.GateStore = (*DB)(nil)

func cameraInSite(tx *sql.Tx, siteID, cameraID string) error {
	var one int
	if err := tx.QueryRow(`SELECT 1 FROM cameras WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID).Scan(&one); err == sql.ErrNoRows {
		return ports.ErrNotFound
	} else {
		return err
	}
}

func (d *DB) GateLine(ctx context.Context, siteID, cameraID string) (ports.GateLine, error) {
	var l ports.GateLine
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		e := tx.QueryRow(`SELECT x1,y1,x2,y2 FROM gate_lines WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID).Scan(&l.X1, &l.Y1, &l.X2, &l.Y2)
		if e == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		return e
	})
	return l, err
}

func (d *DB) SetGateLine(ctx context.Context, siteID, cameraID string, l ports.GateLine) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := cameraInSite(tx, siteID, cameraID); err != nil {
			return err
		}
		_, err := tx.Exec(`INSERT INTO gate_lines (site_id,camera_id,x1,y1,x2,y2,updated_at) VALUES ($1,$2,$3,$4,$5,$6,now())
			ON CONFLICT (site_id,camera_id) DO UPDATE SET x1=EXCLUDED.x1,y1=EXCLUDED.y1,x2=EXCLUDED.x2,y2=EXCLUDED.y2,updated_at=now()`,
			siteID, cameraID, l.X1, l.Y1, l.X2, l.Y2)
		return err
	})
}

func (d *DB) DeleteGateLine(ctx context.Context, siteID, cameraID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, err := tx.Exec(`DELETE FROM gate_lines WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID)
		return err
	})
}

func (d *DB) RecordGate(ctx context.Context, siteID, cameraID string, bucket time.Time, in, out int) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := cameraInSite(tx, siteID, cameraID); err != nil {
			return err
		}
		if dup, err := batchSeen(tx, siteID, ports.BatchIDFrom(ctx)); err != nil || dup {
			return err
		}
		_, err := tx.Exec(`INSERT INTO gate_counts (site_id,camera_id,bucket,in_count,out_count) VALUES ($1,$2,$3,$4,$5)
			ON CONFLICT (site_id,camera_id,bucket) DO UPDATE SET in_count=gate_counts.in_count+EXCLUDED.in_count, out_count=gate_counts.out_count+EXCLUDED.out_count`,
			siteID, cameraID, bucket, in, out)
		return err
	})
}

func (d *DB) GateBuckets(ctx context.Context, siteID string, from, to time.Time) ([]ports.GateBucket, string, error) {
	var out []ports.GateBucket
	tz := "UTC"
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var t sql.NullString
		if e := tx.QueryRow(`SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&t); e == nil && t.Valid && t.String != "" {
			tz = t.String
		}
		rows, err := tx.Query(`SELECT camera_id, bucket, in_count, out_count FROM gate_counts WHERE site_id=$1 AND bucket >= $2 AND bucket < $3 ORDER BY bucket`, siteID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var b ports.GateBucket
			if err := rows.Scan(&b.CameraID, &b.Start, &b.In, &b.Out); err != nil {
				return err
			}
			out = append(out, b)
		}
		return rows.Err()
	})
	return out, tz, err
}

// batchSeen records a batch id inside the caller's transaction and reports whether it was stored before.
func batchSeen(tx *sql.Tx, siteID, batchID string) (bool, error) {
	if batchID == "" {
		return false, nil
	}
	res, err := tx.Exec(`INSERT INTO ingest_batches (site_id,batch_id) VALUES ($1,$2) ON CONFLICT DO NOTHING`, siteID, batchID)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n == 0, nil
}
