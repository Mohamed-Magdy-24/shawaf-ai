package postgres

import (
	"context"
	"database/sql"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

var _ ports.CredentialStore = (*DB)(nil)

func (d *DB) FindOperatorForLogin(ctx context.Context, username string) (ports.OperatorLogin, error) {
	var o ports.OperatorLogin
	var locked sql.NullTime
	err := d.pool.QueryRowContext(ctx, `SELECT id, password_hash, role, display_name, allowed_sites, disabled, credential_version, locked_until FROM operators WHERE username = $1`, username).
		Scan(&o.ID, &o.PasswordHash, &o.Role, &o.DisplayName, pq.Array(&o.AllowedSites), &o.Disabled, &o.CredentialVersion, &locked)
	if locked.Valid {
		t := locked.Time
		o.LockedUntil = &t
	}
	return o, err
}

func (d *DB) RecordFailedLogin(ctx context.Context, operatorID string) {
	_, _ = d.pool.ExecContext(ctx, `UPDATE operators SET failed_logins=failed_logins+1,locked_until=CASE WHEN failed_logins+1>=$2 THEN NOW()+make_interval(mins => $3) ELSE locked_until END WHERE id=$1`, operatorID, ports.LockoutAfterFailedLogins, ports.LockoutMinutes)
}

func (d *DB) ClearFailedLogins(ctx context.Context, operatorID string) {
	_, _ = d.pool.ExecContext(ctx, `UPDATE operators SET failed_logins=0,locked_until=NULL WHERE id=$1`, operatorID)
}

func (d *DB) SignOutEverywhere(ctx context.Context, operatorID, tokenID string, revokedUntil time.Time) error {
	tx, err := d.pool.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `UPDATE operators SET credential_version=credential_version+1 WHERE id=$1`, operatorID); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO revoked_tokens(token_id,operator_id,expires_at) VALUES($1,$2,$3) ON CONFLICT DO NOTHING`, tokenID, operatorID, revokedUntil); err != nil {
		return err
	}
	return tx.Commit()
}

func (d *DB) GetOperatorRefreshState(ctx context.Context, operatorID string) (ports.OperatorRefreshState, error) {
	var st ports.OperatorRefreshState
	err := d.pool.QueryRowContext(ctx, `SELECT username, role, allowed_sites, disabled, credential_version FROM operators WHERE id=$1`, operatorID).
		Scan(&st.Username, &st.Role, pq.Array(&st.AllowedSites), &st.Disabled, &st.CredentialVersion)
	return st, err
}

func (d *DB) RotateRefreshToken(ctx context.Context, tokenID, operatorID string) (string, bool) {
	var family string
	err := d.pool.QueryRowContext(ctx, `UPDATE refresh_tokens SET used_at=NOW() WHERE token_id=$1 AND operator_id=$2 AND used_at IS NULL AND expires_at>NOW() RETURNING family_id`, tokenID, operatorID).Scan(&family)
	return family, err == nil
}

func (d *DB) UsedRefreshTokenFamily(ctx context.Context, tokenID, operatorID string) (string, bool) {
	var family string
	var usedAt sql.NullTime
	err := d.pool.QueryRowContext(ctx, `SELECT family_id, used_at FROM refresh_tokens WHERE token_id=$1 AND operator_id=$2`, tokenID, operatorID).Scan(&family, &usedAt)
	return family, err == nil && usedAt.Valid
}

func (d *DB) RevokeRefreshFamily(ctx context.Context, familyID, operatorID string) {
	_, _ = d.pool.ExecContext(ctx, `DELETE FROM refresh_tokens WHERE family_id=$1`, familyID)
	_, _ = d.pool.ExecContext(ctx, `UPDATE operators SET credential_version=credential_version+1 WHERE id=$1`, operatorID)
}

func (d *DB) StoreRefreshToken(ctx context.Context, tokenID, familyID, operatorID string, expiresAt time.Time) error {
	if _, err := d.pool.ExecContext(ctx, `INSERT INTO refresh_tokens(token_id,family_id,operator_id,expires_at) VALUES($1,$2,$3,$4)`, tokenID, familyID, operatorID, expiresAt); err != nil {
		return err
	}
	_, _ = d.pool.ExecContext(ctx, `DELETE FROM refresh_tokens WHERE expires_at < NOW() - INTERVAL '1 day'`)
	return nil
}

func (d *DB) HasSignedInFromIP(ctx context.Context, operatorID, ip string) bool {
	var ok bool
	err := d.pool.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM audit_logs WHERE user_id=$1 AND action='LOGIN_SUCCESS' AND details_json->>'ip'=$2)`, operatorID, ip).Scan(&ok)
	return err == nil && ok
}
