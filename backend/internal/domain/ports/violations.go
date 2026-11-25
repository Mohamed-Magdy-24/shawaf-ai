package ports

import (
	"context"
	"time"
)

// ViolationRecord is a stored violation with its camera and site names.
type ViolationRecord struct {
	ID, CameraID, CameraName, SiteID, SiteName string
	Type, SnapshotPath, Status, Notes          string
	PersonID, AcknowledgedBy, ResolvedBy       *string
	AcknowledgedAt, ResolvedAt                 *time.Time
	CreatedAt, UpdatedAt                       time.Time
}

// ViolationStore reads and transitions violations inside one site's tenant scope.
type ViolationStore interface {
	// FindViolation returns found=false when the violation is not in that site.
	FindViolation(ctx context.Context, siteID, violationID string) (rec ViolationRecord, found bool)
	// TransitionViolation applies ACKNOWLEDGED, RESOLVED or FALSE_POSITIVE to the violation and its linked event
	// in one transaction. It returns a domain.ErrInvalidState error when the workflow forbids the move.
	TransitionViolation(ctx context.Context, siteID, violationID, newStatus, notes, actor string, now time.Time) (ViolationRecord, error)
}
