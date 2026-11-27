package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.SafetyStore = (*DB)(nil)

func (d *DB) EnabledRules(ctx context.Context, siteID string) (map[string]bool, error) {
	out := map[string]bool{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT rule, enabled FROM safety_rules WHERE site_id=$1`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var k string
			var e bool
			if err := rows.Scan(&k, &e); err != nil {
				return err
			}
			out[k] = e
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) SetRule(ctx context.Context, siteID, rule string, enabled bool) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRow(`SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		_, err := tx.Exec(`INSERT INTO safety_rules (site_id, rule, enabled, updated_at) VALUES ($1,$2,$3,now())
			ON CONFLICT (site_id, rule) DO UPDATE SET enabled=EXCLUDED.enabled, updated_at=now()`, siteID, rule, enabled)
		return err
	})
}

func (d *DB) RecordSignal(ctx context.Context, siteID string, s ports.SafetySignal) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := cameraInSite(tx, siteID, s.CameraID); err != nil {
			return err
		}
		_, err := tx.Exec(`INSERT INTO safety_signals (id, site_id, camera_id, kind, occurred_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT (id) DO NOTHING`,
			s.ID, siteID, s.CameraID, s.Kind, s.OccurredAt)
		return err
	})
}

func (d *DB) ListSignals(ctx context.Context, siteID, status string, limit int) ([]ports.SafetySignal, error) {
	var out []ports.SafetySignal
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT id, camera_id, kind, occurred_at, status, reviewed_at, COALESCE(reviewed_by,'') FROM safety_signals
			WHERE site_id=$1 AND ($2 = '' OR status=$2) ORDER BY occurred_at DESC LIMIT $3`, siteID, status, limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var s ports.SafetySignal
			var rv sql.NullTime
			if err := rows.Scan(&s.ID, &s.CameraID, &s.Kind, &s.OccurredAt, &s.Status, &rv, &s.ReviewedBy); err != nil {
				return err
			}
			if rv.Valid {
				t := rv.Time
				s.ReviewedAt = &t
			}
			out = append(out, s)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) ReviewSignal(ctx context.Context, siteID, id, status, by string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.Exec(`UPDATE safety_signals SET status=$3, reviewed_at=now(), reviewed_by=$4 WHERE site_id=$1 AND id=$2`, siteID, id, status, by)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}
