package postgres

import (
	"context"

	"github.com/lib/pq"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.OperatorSessionStore = (*DB)(nil)

func (d *DB) IsTokenRevoked(ctx context.Context, tokenID string) (bool, error) {
	var revoked bool
	err := d.pool.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM revoked_tokens WHERE token_id = $1)", tokenID).Scan(&revoked)
	return revoked, err
}

func (d *DB) GetOperatorState(ctx context.Context, operatorID string) (ports.OperatorState, error) {
	var st ports.OperatorState
	err := d.pool.QueryRowContext(ctx, "SELECT disabled,credential_version,role,allowed_sites FROM operators WHERE id=$1", operatorID).
		Scan(&st.Disabled, &st.CredentialVersion, &st.Role, pq.Array(&st.AllowedSites))
	return st, err
}

func (d *DB) SessionStillValid(ctx context.Context, operatorID string, credentialVersion int64, siteID, tokenID string) bool {
	var ok bool
	e := d.pool.QueryRowContext(ctx, `SELECT NOT disabled AND credential_version=$2 AND role IN ('admin','operator') AND (role='admin' OR $3=ANY(allowed_sites)) AND NOT EXISTS(SELECT 1 FROM revoked_tokens WHERE token_id=$4) FROM operators WHERE id=$1`,
		operatorID, credentialVersion, siteID, tokenID).Scan(&ok)
	return e == nil && ok
}

func (d *DB) ListOperators(ctx context.Context) ([]ports.OperatorSummary, error) {
	rows, err := d.pool.QueryContext(ctx, `SELECT id,username,disabled,role='admin' FROM operators ORDER BY username`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ports.OperatorSummary{}
	for rows.Next() {
		var o ports.OperatorSummary
		if rows.Scan(&o.ID, &o.Username, &o.Disabled, &o.IsAdmin) == nil {
			out = append(out, o)
		}
	}
	return out, rows.Err()
}

func (d *DB) SetOperatorDisabled(ctx context.Context, operatorID string, disabled bool) (int64, error) {
	res, err := d.pool.ExecContext(ctx, `UPDATE operators SET disabled=$1,credential_version=credential_version+1 WHERE id=$2 AND role='operator'`, disabled, operatorID)
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}

func (d *DB) DeleteOperator(ctx context.Context, operatorID string) (int64, error) {
	res, err := d.pool.ExecContext(ctx, `DELETE FROM operators WHERE id=$1 AND role='operator'`, operatorID)
	if err != nil {
		return 0, err
	}
	return res.RowsAffected()
}
