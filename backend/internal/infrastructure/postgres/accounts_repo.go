package postgres

import (
	"context"
	"errors"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

func stepErr(name string, e error) error {
	reason := "state"
	if e != nil {
		var pe *pq.Error
		if errors.As(e, &pe) {
			reason = "pg " + string(pe.Code) + ": " + pe.Message
		} else {
			reason = e.Error()
		}
	}
	return &ports.StepError{Step: name, Reason: reason}
}

func (d *DB) BootstrapAdmin(ctx context.Context, user, hash string) error {
	tx, e := d.pool.BeginTx(ctx, nil)
	if e != nil {
		return stepErr("database-connect", e)
	}
	defer tx.Rollback()
	if _, e = tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(78501922)`); e != nil {
		return stepErr("lock", e)
	}
	var initialized bool
	if e = tx.QueryRowContext(ctx, `SELECT initialized FROM account_installation WHERE id=TRUE FOR UPDATE`).Scan(&initialized); e != nil {
		return stepErr("read-installation-row", e)
	}
	if initialized {
		return stepErr("already-initialized", errors.New("bootstrap already completed; a first admin was created earlier"))
	}
	var count int
	if e = tx.QueryRowContext(ctx, `SELECT count(*) FROM operators`).Scan(&count); e != nil {
		return stepErr("count-operators", e)
	}
	if count != 0 {
		return stepErr("operators-not-empty", errors.New("operators table already has accounts"))
	}
	if _, e = tx.ExecContext(ctx, `INSERT INTO operators(id,username,password_hash,display_name,role,allowed_sites) VALUES($1,$2,$3,$2,'admin',ARRAY(SELECT id::text FROM sites))`, uuid.NewString(), user, hash); e != nil {
		return stepErr("insert-admin", e)
	}
	if _, e = tx.ExecContext(ctx, `UPDATE account_installation SET initialized=TRUE WHERE id=TRUE`); e != nil {
		return stepErr("mark-initialized", e)
	}
	if e = tx.Commit(); e != nil {
		return stepErr("commit", e)
	}
	return nil
}

func (d *DB) CreateOperator(ctx context.Context, user, hash string) error {
	// Usernames are unique ignoring case, so "Ali" and "ali" can never be two different people.
	res, e := d.pool.ExecContext(ctx, `INSERT INTO operators(id,username,password_hash,display_name,role,allowed_sites)
		SELECT $1::uuid,$2::varchar,$3::varchar,$2::varchar,'operator',ARRAY(SELECT id::text FROM sites)
		WHERE NOT EXISTS (SELECT 1 FROM operators WHERE lower(username)=lower($2::text))`, uuid.NewString(), user, hash)
	if e != nil {
		return e
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ports.ErrUsernameTaken
	}
	return nil
}

func (d *DB) OperatorUsername(ctx context.Context, id string) (string, error) {
	var user string
	if e := d.pool.QueryRowContext(ctx, `SELECT username FROM operators WHERE id=$1`, id).Scan(&user); e != nil {
		return "", e
	}
	return user, nil
}

func (d *DB) ResetOperatorPassword(ctx context.Context, id, hash string) (int64, error) {
	res, e := d.pool.ExecContext(ctx, `UPDATE operators SET password_hash=$1,credential_version=credential_version+1,failed_logins=0,locked_until=NULL,updated_at=NOW() WHERE id=$2`, hash, id)
	if e != nil {
		return 0, e
	}
	return res.RowsAffected()
}

func (d *DB) ResetAdminPassword(ctx context.Context, user, hash string) (int64, error) {
	res, e := d.pool.ExecContext(ctx, `UPDATE operators SET password_hash=$1,credential_version=credential_version+1,failed_logins=0,locked_until=NULL,disabled=FALSE,updated_at=NOW() WHERE username=$2 AND role='admin'`, hash, user)
	if e != nil {
		return 0, e
	}
	return res.RowsAffected()
}
