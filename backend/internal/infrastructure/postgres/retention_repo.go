package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.RetentionStore = (*DB)(nil)

func (d *DB) GetEvidenceDays(ctx context.Context, siteID string) (int, error) {
	days := 0
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		err := tx.QueryRow(`SELECT evidence_days FROM site_retention WHERE site_id=$1`, siteID).Scan(&days)
		if err == sql.ErrNoRows {
			return nil
		}
		return err
	})
	return days, err
}

func (d *DB) SetEvidenceDays(ctx context.Context, siteID string, days int) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, err := tx.Exec(`INSERT INTO site_retention (site_id, evidence_days, updated_at) VALUES ($1,$2,now())
			ON CONFLICT (site_id) DO UPDATE SET evidence_days=EXCLUDED.evidence_days, updated_at=now()`, siteID, days)
		return err
	})
}
