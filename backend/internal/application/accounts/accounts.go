// Package accounts owns local bootstrap and password changes. It has no public
// bootstrap HTTP handler. Passwords are never included in errors or audit data.
package accounts

import (
	"context"
	"errors"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"regexp"
	"strings"
	"unicode/utf8"
)

var ErrInput = errors.New("use a username of 3-64 letters, numbers, dots, underscores or hyphens, and a password of 14-256 characters without surrounding spaces")
var ErrUnavailable = errors.New("account operation unavailable; check the account and installation state locally")
var ErrUsernameTaken = errors.New("that username is already taken (usernames ignore upper and lower case)")
var usernamePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_.-]{2,63}$`)

// Hasher turns a password into a stored hash. The application layer may not import
// infrastructure, so the composition root (cmd/edged, httpapi) assigns the real one.
var Hasher = func(string) (string, error) { return "", ErrUnavailable }

func ValidUsername(s string) bool { return usernamePattern.MatchString(s) }
func Validate(user, password string) error {
	if !ValidUsername(user) || utf8.RuneCountInString(password) < 14 || len(password) > 256 || password[0] == ' ' || password[len(password)-1] == ' ' {
		return ErrInput
	}
	if weakPassword(user, password) {
		return ErrInput
	}
	return nil
}

// weakPassword rejects long but guessable passwords: digits only, very few different characters
// (aaaaaaaaaaaaaaaa, 1212121212121212), or one that contains the username.
func weakPassword(user, password string) bool {
	distinct := map[rune]bool{}
	digitsOnly := true
	for _, r := range password {
		distinct[r] = true
		if r < '0' || r > '9' {
			digitsOnly = false
		}
	}
	return digitsOnly || len(distinct) < 6 || strings.Contains(strings.ToLower(password), strings.ToLower(user))
}

// step wraps ErrUnavailable with the failing step and the database's own
// non-secret reason so a local operator can tell the causes apart.
func step(name string, e error) error {
	reason := "state"
	if e != nil {
		reason = e.Error()
	}
	return fmt.Errorf("%w [step=%s; %s]", ErrUnavailable, name, reason)
}

func Bootstrap(ctx context.Context, store ports.AccountStore, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return step("hash", e)
	}
	if e = store.BootstrapAdmin(ctx, user, hash); e != nil {
		var se *ports.StepError
		if errors.As(e, &se) {
			return step(se.Step, errors.New(se.Reason))
		}
		return step("bootstrap", e)
	}
	return nil
}

func Create(ctx context.Context, store ports.AccountStore, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return ErrUnavailable
	}
	if e := store.CreateOperator(ctx, user, hash); e != nil {
		if errors.Is(e, ports.ErrUsernameTaken) {
			return ErrUsernameTaken
		}
		return ErrUnavailable
	}
	return nil
}

func Reset(ctx context.Context, store ports.AccountStore, id, password string) error {
	if e := Validate("valid-user", password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return ErrUnavailable
	}
	if n, e := store.ResetOperatorPassword(ctx, id, hash); e != nil || n != 1 {
		return ErrUnavailable
	}
	return nil
}

// ResetAdminByUsername sets a new password for the existing admin account only.
// It is reachable only through the local Docker command, never over HTTP.
func ResetAdminByUsername(ctx context.Context, store ports.AccountStore, user, password string) error {
	if e := Validate(user, password); e != nil {
		return e
	}
	hash, e := Hasher(password)
	if e != nil {
		return step("hash", e)
	}
	n, e := store.ResetAdminPassword(ctx, user, hash)
	if e != nil {
		return step("update-admin", e)
	}
	if n != 1 {
		return step("find-admin", errors.New("no admin account with that username"))
	}
	return nil
}
