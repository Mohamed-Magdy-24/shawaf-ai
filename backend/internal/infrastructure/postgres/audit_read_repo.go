package postgres

import (
	"context"
	"database/sql"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.AuditReader = (*DB)(nil)

// ListAudit returns audit rows newest first. Rows before BeforeID are returned so the caller can page.
func (d *DB) ListAudit(ctx context.Context, q ports.AuditQuery) ([]ports.AuditRow, error) {
	rows, err := d.pool.QueryContext(ctx, `
		SELECT id, created_at, COALESCE(site_id::text, ''), COALESCE(actor_type, ''), COALESCE(actor_label, ''),
		       action, resource, COALESCE(details_json::text, '{}')
		FROM audit_logs
		WHERE ($1 = '' OR action = $1)
		  AND ($2 = '' OR site_id::text = $2)
		  AND ($3 = 0 OR id < $3)
		ORDER BY id DESC
		LIMIT $4`, q.Action, q.SiteID, q.BeforeID, q.Limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []ports.AuditRow
	for rows.Next() {
		var r ports.AuditRow
		var details string
		if err := rows.Scan(&r.ID, &r.At, &r.SiteID, &r.ActorType, &r.ActorLabel, &r.Action, &r.Resource, &details); err != nil {
			return nil, err
		}
		r.DetailsJSON = []byte(details)
		out = append(out, r)
	}
	return out, rows.Err()
}

// SecuritySummary counts sign-ins from the audit trail and the state of the accounts table.
func (d *DB) SecuritySummary(ctx context.Context) (ports.SecuritySummary, error) {
	var s ports.SecuritySummary
	var last sql.NullTime
	err := d.pool.QueryRowContext(ctx, `
		SELECT
			COUNT(*) FILTER (WHERE action = 'LOGIN_SUCCESS'),
			COUNT(*) FILTER (WHERE action = 'LOGIN_FAILURE'),
			COUNT(*) FILTER (WHERE action = 'REFRESH_TOKEN_REUSE'),
			MAX(created_at) FILTER (WHERE action = 'LOGIN_FAILURE')
		FROM audit_logs WHERE created_at >= NOW() - INTERVAL '24 hours'`).
		Scan(&s.LoginSuccess24h, &s.LoginFailure24h, &s.TokenReuse24h, &last)
	if err != nil {
		return s, err
	}
	if last.Valid {
		t := last.Time
		s.LastLoginFailureAt = &t
	}
	err = d.pool.QueryRowContext(ctx, `
		SELECT
			COUNT(*) FILTER (WHERE locked_until > NOW()),
			COUNT(*) FILTER (WHERE disabled),
			COUNT(*) FILTER (WHERE NOT disabled),
			COUNT(*) FILTER (WHERE role = 'admin' AND NOT disabled)
		FROM operators`).Scan(&s.LockedAccounts, &s.DisabledAccounts, &s.ActiveAccounts, &s.AdminAccounts)
	return s, err
}
