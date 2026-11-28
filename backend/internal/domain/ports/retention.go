package ports

import "context"

// RetentionStore keeps how many days a site holds violation evidence. 0 means keep everything.
type RetentionStore interface {
	GetEvidenceDays(ctx context.Context, siteID string) (int, error)
	SetEvidenceDays(ctx context.Context, siteID string, days int) error
}
