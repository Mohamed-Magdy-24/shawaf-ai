package ports

import "context"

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
