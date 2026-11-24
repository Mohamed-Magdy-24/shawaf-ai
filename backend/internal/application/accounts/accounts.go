// Package accounts owns local bootstrap and password changes. It has no public
// bootstrap HTTP handler. Passwords are never included in errors or audit data.
package accounts

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/google/uuid"
	"github.com/lib/pq"
	"regexp"
	"unicode/utf8"
)

var ErrInput = errors.New("use a username of 3-64 letters, numbers, dots, underscores or hyphens, and a password of 14-256 characters without surrounding spaces")
var ErrUnavailable = errors.New("account operation unavailable; check the account and installation state locally")
var usernamePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_.-]{2,63}$`)

// Hasher turns a password into a stored hash. The application layer may not import
// infrastructure, so the composition root (cmd/edged, httpapi) assigns the real one.
var Hasher = func(string) (string, error) { return "", ErrUnavailable }

func ValidUsername(s string) bool { return usernamePattern.MatchString(s) }
func Validate(user, password string) error {
	if !ValidUsername(user) || utf8.RuneCountInString(password) < 14 || len(password) > 256 || password[0] == ' ' || password[len(password)-1] == ' ' {
		return ErrInput
	}
	return nil
}

// step wraps ErrUnavailable with the failing step and the database's own
// non-secret error text so a local operator can tell the causes apart.
func step(name string, e error) error {
	reason := "state"
	if e != nil {
		var pe *pq.Error
		if errors.As(e, &pe) {
			reason = "pg " + string(pe.Code) + ": " + pe.Message
		} else {
			reason = e.Error()
		}
	}
	return fmt.Errorf("%w [step=%s; %s]", ErrUnavailable, name, reason)
}
func Bootstrap(ctx context.Context, db *sql.DB, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return step("hash", e)
	}
	tx, e := db.BeginTx(ctx, nil)
	if e != nil {
		return step("database-connect", e)
	}
	defer tx.Rollback()
	if _, e = tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(78501922)`); e != nil {
		return step("lock", e)
	}
	var initialized bool
	if e = tx.QueryRowContext(ctx, `SELECT initialized FROM account_installation WHERE id=TRUE FOR UPDATE`).Scan(&initialized); e != nil {
		return step("read-installation-row", e)
	}
	if initialized {
		return step("already-initialized", errors.New("bootstrap already completed; a first admin was created earlier"))
	}
	var count int
	if e = tx.QueryRowContext(ctx, `SELECT count(*) FROM operators`).Scan(&count); e != nil {
		return step("count-operators", e)
	}
	if count != 0 {
		return step("operators-not-empty", errors.New("operators table already has accounts"))
	}
	_, e = tx.ExecContext(ctx, `INSERT INTO operators(id,username,password_hash,display_name,role,allowed_sites) VALUES($1,$2,$3,$2,'admin',ARRAY(SELECT id::text FROM sites))`, uuid.NewString(), user, hash)
	if e != nil {
		return step("insert-admin", e)
	}
	if _, e = tx.ExecContext(ctx, `UPDATE account_installation SET initialized=TRUE WHERE id=TRUE`); e != nil {
		return step("mark-initialized", e)
	}
	if e = tx.Commit(); e != nil {
		return step("commit", e)
	}
	return nil
}
func Create(ctx context.Context, db *sql.DB, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return ErrUnavailable
	}
	_, e = db.ExecContext(ctx, `INSERT INTO operators(id,username,password_hash,display_name,role,allowed_sites) VALUES($1,$2,$3,$2,'operator',ARRAY(SELECT id::text FROM sites))`, uuid.NewString(), user, hash)
	if e != nil {
		return ErrUnavailable
	}
	return nil
}
func Reset(ctx context.Context, db *sql.DB, id, password string) error {
	if e := Validate("valid-user", password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return ErrUnavailable
	}
	res, e := db.ExecContext(ctx, `UPDATE operators SET password_hash=$1,credential_version=credential_version+1,failed_logins=0,locked_until=NULL,updated_at=NOW() WHERE id=$2`, hash, id)
	if e != nil {
		return ErrUnavailable
	}
	n, _ := res.RowsAffected()
	if n != 1 {
		return ErrUnavailable
	}
	return nil
}

// ResetAdminByUsername sets a new password for the existing admin account only.
// It is reachable only through the local Docker command, never over HTTP.
func ResetAdminByUsername(ctx context.Context, db *sql.DB, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := crypto.HashPassword(password)
	if e != nil {
		return step("hash", e)
	}
	res, e := db.ExecContext(ctx, `UPDATE operators SET password_hash=$1,credential_version=credential_version+1,failed_logins=0,locked_until=NULL,disabled=FALSE,updated_at=NOW() WHERE username=$2 AND role='admin'`, hash, user)
	if e != nil {
		return step("update-admin", e)
	}
	if n, _ := res.RowsAffected(); n != 1 {
		return step("find-admin", errors.New("no admin account with that username"))
	}
	return nil
}
