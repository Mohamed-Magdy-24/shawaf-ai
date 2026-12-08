package ports

import (
	"context"
	"errors"
)

// StepError reports which step of a multi-step account operation failed, with the
// database's non-secret reason, so a local operator can tell causes apart.
type StepError struct{ Step, Reason string }

func (e *StepError) Error() string { return e.Step + ": " + e.Reason }

// AccountStore persists operator accounts. Hashes are produced by the caller.
type AccountStore interface {
	// BootstrapAdmin creates the first admin once; it fails with *StepError otherwise.
	BootstrapAdmin(ctx context.Context, username, hash string) error
	CreateOperator(ctx context.Context, username, hash string) error
	// ResetOperatorPassword returns the number of accounts changed.
	ResetOperatorPassword(ctx context.Context, id, hash string) (int64, error)
	// OperatorUsername returns the username of the account with this id, so a
	// password reset can validate the new password against the real username.
	OperatorUsername(ctx context.Context, id string) (string, error)
	// ResetAdminPassword re-enables and resets the admin with that username.
	ResetAdminPassword(ctx context.Context, username, hash string) (int64, error)
}

// ErrUsernameTaken is returned when an account with the same username, ignoring upper and lower case, exists.
var ErrUsernameTaken = errors.New("username already taken")
