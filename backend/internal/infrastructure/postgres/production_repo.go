package postgres

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.ProductionStore = (*DB)(nil)

func (d *DB) RecordProductionSnapshot(ctx context.Context, siteID string, c ports.ProductionCounts) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		skuMix, err := json.Marshal(c.SKUMix)
		if err != nil {
			return err
		}
		perCarton, err := json.Marshal(c.BagsPerCarton)
		if err != nil {
			return err
		}
		_, err = tx.Exec(`INSERT INTO production_snapshots
			(site_id, window_start, window_end, raw_cakes, raw_rejects, bags, packing_rejects, cartons_sealed, sku_mix, bags_per_carton, reported_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,now())
			ON CONFLICT (site_id, window_start, window_end) DO UPDATE SET
				raw_cakes=EXCLUDED.raw_cakes, raw_rejects=EXCLUDED.raw_rejects, bags=EXCLUDED.bags,
				packing_rejects=EXCLUDED.packing_rejects, cartons_sealed=EXCLUDED.cartons_sealed,
				sku_mix=EXCLUDED.sku_mix, bags_per_carton=EXCLUDED.bags_per_carton, reported_at=now()`,
			siteID, c.WindowStart, c.WindowEnd, c.RawCakes, c.RawRejects, c.Bags, c.PackingRejects, c.CartonsSealed, skuMix, perCarton)
		return err
	})
}

func (d *DB) ProductionSnapshots(ctx context.Context, siteID string, from, to time.Time) ([]ports.ProductionCounts, string, error) {
	var out []ports.ProductionCounts
	tz := "UTC"
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var t sql.NullString
		if e := tx.QueryRow(`SELECT timezone FROM sites WHERE id=$1`, siteID).Scan(&t); e == nil && t.Valid && t.String != "" {
			tz = t.String
		}
		rows, err := tx.Query(`SELECT window_start, window_end, raw_cakes, raw_rejects, bags, packing_rejects, cartons_sealed, sku_mix, bags_per_carton
			FROM production_snapshots WHERE site_id=$1 AND window_start >= $2 AND window_start < $3 ORDER BY window_start`, siteID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var c ports.ProductionCounts
			var skuMix, perCarton []byte
			if err := rows.Scan(&c.WindowStart, &c.WindowEnd, &c.RawCakes, &c.RawRejects, &c.Bags, &c.PackingRejects, &c.CartonsSealed, &skuMix, &perCarton); err != nil {
				return err
			}
			if len(skuMix) > 0 {
				if err := json.Unmarshal(skuMix, &c.SKUMix); err != nil {
					return err
				}
			}
			if len(perCarton) > 0 {
				if err := json.Unmarshal(perCarton, &c.BagsPerCarton); err != nil {
					return err
				}
			}
			out = append(out, c)
		}
		return rows.Err()
	})
	return out, tz, err
}
