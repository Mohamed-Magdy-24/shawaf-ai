package ports

import (
	"context"
	"time"
)

// AuditEntry is one append-only platform audit record.
type AuditEntry struct {
	SiteID, UserID        *string
	ActorType, ActorLabel string
	Action, Resource      string
	DetailsJSON           []byte
}

// AuditStore appends to the immutable platform audit log and reports database health.
type AuditStore interface {
	AppendAudit(ctx context.Context, e AuditEntry) error
	// Ping reports whether the database answers.
	Ping(ctx context.Context) error
}

// The sign-in lockout rule: this many failed sign-ins lock the account for this many minutes.
const (
	LockoutAfterFailedLogins = 5
	LockoutMinutes           = 15
)

// AuditRow is one audit record as an administrator reads it.
type AuditRow struct {
	ID          int64
	At          time.Time
	SiteID      string
	ActorType   string
	ActorLabel  string
	Action      string
	Resource    string
	DetailsJSON []byte
}

// AuditQuery narrows the audit list. Zero values mean "no filter". BeforeID pages backwards (older rows).
type AuditQuery struct {
	Action   string
	SiteID   string
	BeforeID int64
	Limit    int
}

// SecuritySummary counts what the audit trail and the accounts table say about the last 24 hours.
type SecuritySummary struct {
	LoginSuccess24h, LoginFailure24h, TokenReuse24h  int
	LockedAccounts, DisabledAccounts, ActiveAccounts int
	AdminAccounts                                    int
	LastLoginFailureAt                               *time.Time
}

// AuditReader lets an administrator read the audit trail and the security counters.
type AuditReader interface {
	ListAudit(ctx context.Context, q AuditQuery) ([]AuditRow, error)
	SecuritySummary(ctx context.Context) (SecuritySummary, error)
}
