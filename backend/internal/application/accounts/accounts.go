// Package accounts owns local bootstrap and password changes. It has no public
// bootstrap HTTP handler. Passwords are never included in errors or audit data.
package accounts

import (
	"context"
	"database/sql"
	"errors"
	"github.com/google/uuid"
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
func Bootstrap(ctx context.Context, db *sql.DB, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return ErrUnavailable
	}
	tx, e := db.BeginTx(ctx, nil)
	if e != nil {
		return ErrUnavailable
	}
	defer tx.Rollback()
	if _, e = tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(78501922)`); e != nil {
		return ErrUnavailable
	}
	var initialized bool
	if e = tx.QueryRowContext(ctx, `SELECT initialized FROM account_installation WHERE id=TRUE FOR UPDATE`).Scan(&initialized); e != nil || initialized {
		return ErrUnavailable
	}
	var count int
	if e = tx.QueryRowContext(ctx, `SELECT count(*) FROM operators`).Scan(&count); e != nil || count != 0 {
		return ErrUnavailable
	}
	_, e = tx.ExecContext(ctx, `INSERT INTO operators(id,username,password_hash,display_name,role,allowed_sites) VALUES($1,$2,$3,$2,'admin',ARRAY(SELECT id::text FROM sites))`, uuid.NewString(), user, hash)
	if e != nil {
		return ErrUnavailable
	}
	if _, e = tx.ExecContext(ctx, `UPDATE account_installation SET initialized=TRUE WHERE id=TRUE`); e != nil {
		return ErrUnavailable
	}
	return tx.Commit()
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
