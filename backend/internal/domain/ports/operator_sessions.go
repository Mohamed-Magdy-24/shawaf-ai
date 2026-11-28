package ports

import "context"

// OperatorState is what the API needs to decide if a signed-in operator may keep using a session.
type OperatorState struct {
	Disabled          bool
	CredentialVersion int64
	Role              string
	// AllowedSites is the live site list. A token's site claims can only narrow to it.
	AllowedSites []string
}

// OperatorSummary is one row of the admin account list.
type OperatorSummary struct {
	ID       string
	Username string
	Disabled bool
	IsAdmin  bool
}

// OperatorSessionStore answers session and account questions for the API layer.
type OperatorSessionStore interface {
	IsTokenRevoked(ctx context.Context, tokenID string) (bool, error)
	// GetOperatorState returns sql.ErrNoRows-style errors when the operator does not exist.
	GetOperatorState(ctx context.Context, operatorID string) (OperatorState, error)
	// SessionStillValid is the cheap re-check used by long-lived streams: the operator is enabled,
	// the credential version matches, a non-admin may use the site, and the token is not revoked.
	SessionStillValid(ctx context.Context, operatorID string, credentialVersion int64, siteID, tokenID string) bool
	ListOperators(ctx context.Context) ([]OperatorSummary, error)
	// SetOperatorDisabled changes a non-admin account and invalidates its sessions. It returns the rows changed.
	SetOperatorDisabled(ctx context.Context, operatorID string, disabled bool) (int64, error)
	// DeleteOperator removes a non-admin account for good and returns the rows removed. Audit rows keep the id.
	DeleteOperator(ctx context.Context, operatorID string) (int64, error)
}
