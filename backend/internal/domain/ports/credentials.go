package ports

import (
	"context"
	"time"
)

// OperatorLogin is the stored record used to check a sign-in.
type OperatorLogin struct {
	ID                string
	PasswordHash      string
	Role              string
	DisplayName       string
	AllowedSites      []string
	Disabled          bool
	CredentialVersion int64
	LockedUntil       *time.Time
}

// OperatorRefreshState is what a token refresh needs to know about the account.
type OperatorRefreshState struct {
	Username          string
	Role              string
	AllowedSites      []string
	Disabled          bool
	CredentialVersion int64
}

// CredentialStore holds sign-in, lockout and refresh-token state.
type CredentialStore interface {
	FindOperatorForLogin(ctx context.Context, username string) (OperatorLogin, error)
	// RecordFailedLogin counts a failure and locks the account for 15 minutes after the fifth.
	RecordFailedLogin(ctx context.Context, operatorID string)
	ClearFailedLogins(ctx context.Context, operatorID string)
	// HasSignedInFromIP reports whether this account has a recorded successful sign-in from that address.
	HasSignedInFromIP(ctx context.Context, operatorID, ip string) bool
	// SignOutEverywhere raises the credential version and revokes the presented token in one transaction.
	SignOutEverywhere(ctx context.Context, operatorID, tokenID string, revokedUntil time.Time) error
	GetOperatorRefreshState(ctx context.Context, operatorID string) (OperatorRefreshState, error)
	// RotateRefreshToken marks a refresh token used exactly once. ok is false when it was already used, expired or unknown.
	RotateRefreshToken(ctx context.Context, tokenID, operatorID string) (familyID string, ok bool)
	// UsedRefreshTokenFamily reports the family of a token that exists and was already used (a copied token).
	UsedRefreshTokenFamily(ctx context.Context, tokenID, operatorID string) (familyID string, wasUsed bool)
	// RevokeRefreshFamily ends a token family and signs the account out everywhere.
	RevokeRefreshFamily(ctx context.Context, familyID, operatorID string)
	StoreRefreshToken(ctx context.Context, tokenID, familyID, operatorID string, expiresAt time.Time) error
}
