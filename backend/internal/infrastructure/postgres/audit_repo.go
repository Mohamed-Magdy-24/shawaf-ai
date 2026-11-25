package postgres

import (
	"context"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.AuditStore = (*DB)(nil)

func (d *DB) AppendAudit(ctx context.Context, e ports.AuditEntry) error {
	_, err := d.pool.ExecContext(ctx, `
		INSERT INTO audit_logs (site_id, user_id, actor_type, actor_label, action, resource, details_json, created_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, NOW())`, e.SiteID, e.UserID, e.ActorType, e.ActorLabel, e.Action, e.Resource, e.DetailsJSON)
	if err != nil {
		// Fallback for schemas without the actor columns.
		_, err = d.pool.ExecContext(ctx, `
			INSERT INTO audit_logs (site_id, user_id, action, resource, details_json, created_at)
			VALUES ($1, $2, $3, $4, $5, NOW())`, e.SiteID, e.UserID, e.Action, e.Resource, e.DetailsJSON)
	}
	return err
}

func (d *DB) Ping(ctx context.Context) error { return d.pool.PingContext(ctx) }
