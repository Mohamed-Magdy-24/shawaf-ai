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
// (aaaaaaaaaaaaaaaa, 1212121212121212), one that contains the username, or one on the
// common-password deny list below — length alone does not save a password the whole
// internet tries first.
func weakPassword(user, password string) bool {
	distinct := map[rune]bool{}
	digitsOnly := true
	for _, r := range password {
		distinct[r] = true
		if r < '0' || r > '9' {
			digitsOnly = false
		}
	}
	return digitsOnly || len(distinct) < 6 ||
		strings.Contains(strings.ToLower(password), strings.ToLower(user)) ||
		commonPasswords[strings.ToLower(password)]
}

// commonPasswords is a deny list of widely breached passwords long enough to
// pass the length rule (shorter ones are already refused by it). Matching is
// exact and case-insensitive: a passphrase that merely contains one of these
// words among others is not affected.
var commonPasswords = map[string]bool{
	"passwordpassword": true, "password123456": true, "passw0rdpassw0rd": true,
	"administrator1": true, "adminadminadmin": true, "welcome1234567": true,
	"welcomewelcome": true, "changeme123456": true, "letmeinletmein": true,
	"qwertyuiop1234": true, "qwerty12345678": true, "1q2w3e4r5t6y": true,
	"1qaz2wsx3edc4rfv": true, "qazwsxedc12345": true, "zxcvbnm1234567": true,
	"football123456": true, "baseball123456": true, "soccer12345678": true,
	"hockey12345678": true, "iloveyouiloveyou": true, "sunshine123456": true,
	"princess123456": true, "dragon12345678": true, "master12345678": true,
	"superman123456": true, "batman12345678": true, "login123456789": true,
	"1234567890abcd": true, "a1234567890123": true, "aa123456789012": true,
	"michael1234567": true, "jennifer123456": true, "computer123456": true,
	"internet123456": true, "killer12345678": true, "george12345678": true,
	"charlie1234567": true, "thomas12345678": true, "jordan12345678": true,
	"pepper12345678": true, "ginger12345678": true, "marlboro123456": true,
	"diamond1234567": true, "golden12345678": true, "silver12345678": true,
	"copper12345678": true, "happy123456789": true, "freedom1234567": true,
	"america1234567": true, "england1234567": true, "success1234567": true,
	"starwars123456": true, "pokemon1234567": true, "naruto123456789": true,
	"lol12345678901": true, "default1234567": true, "secret12345678": true,
	"summer12345678": true, "winter12345678": true, "monkey12345678": true,
	"shadow12345678": true, "ashley12345678": true, "bailey12345678": true,
	"morgan12345678": true, "taylor12345678": true,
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
	// Validate against the account's real username: the username-containment
	// rule in weakPassword is only meaningful with it, and a placeholder
	// would let a reset set exactly the username-derived passwords the
	// create path rejects.
	user, e := store.OperatorUsername(ctx, id)
	if e != nil {
		return ErrUnavailable
	}
	if e := Validate(user, password); e != nil {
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
