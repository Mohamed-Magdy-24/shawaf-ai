package postgres

import (
	"context"
	"errors"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

var _ ports.SiteStore = (*DB)(nil)

func (d *DB) ListSites(ctx context.Context) ([]ports.SiteRecord, error) {
	rows, err := d.pool.QueryContext(ctx, `SELECT id, name, location, code, timezone, is_active FROM sites ORDER BY name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []ports.SiteRecord
	for rows.Next() {
		var s ports.SiteRecord
		if err := rows.Scan(&s.ID, &s.Name, &s.Location, &s.Code, &s.Timezone, &s.IsActive); err != nil {
			continue
		}
		out = append(out, s)
	}
	return out, rows.Err()
}

func (d *DB) CreateSite(ctx context.Context, s ports.SiteRecord) error {
	_, err := d.pool.ExecContext(ctx, `INSERT INTO sites (id, name, location, code, timezone, is_active) VALUES ($1,$2,$3,$4,$5,true)`, s.ID, s.Name, s.Location, s.Code, s.Timezone)
	var pgErr *pq.Error
	if errors.As(err, &pgErr) && pgErr.Code == "23505" {
		return ports.ErrSiteCodeExists
	}
	return err
}
