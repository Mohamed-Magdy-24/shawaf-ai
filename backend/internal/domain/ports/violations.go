package ports

import (
	"context"
	"errors"
	"time"
)

// ErrUnknownCamera is returned when a violation names a camera that is not registered for the site.
var ErrUnknownCamera = errors.New("unknown camera")

// ViolationFilter narrows a violation list. Empty fields mean no filter.
type ViolationFilter struct {
	Status, Type, CameraID, PersonID string
	// DayStart and DayEnd bound created_at when non-zero.
	DayStart, DayEnd time.Time
}

// NewViolation is a hand-recorded violation.
type NewViolation struct {
	ID, SiteID, CameraID, Type, SnapshotPath, Status, Notes string
	PersonID                                                *string
	CreatedAt                                               time.Time
}

// ViolationRecord is a stored violation with its camera and site names.
type ViolationRecord struct {
	ID, CameraID, CameraName, SiteID, SiteName string
	Type, SnapshotPath, Status, Notes          string
	PersonID, AcknowledgedBy, ResolvedBy       *string
	AcknowledgedAt, ResolvedAt                 *time.Time
	CreatedAt, UpdatedAt                       time.Time
	IncidentID                                 *string
}

// ViolationStore reads and transitions violations inside one site's tenant scope.
type ViolationStore interface {
	ListViolations(ctx context.Context, siteID string, f ViolationFilter) ([]ViolationRecord, error)
	// CreateViolation returns ErrUnknownCamera when the camera is not registered for the site.
	CreateViolation(ctx context.Context, v NewViolation) error
	// FindViolation returns found=false when the violation is not in that site.
	FindViolation(ctx context.Context, siteID, violationID string) (rec ViolationRecord, found bool)
	// TransitionViolation applies ACKNOWLEDGED, RESOLVED or FALSE_POSITIVE to the violation and its linked event
	// in one transaction. It returns a domain.ErrInvalidState error when the workflow forbids the move.
	TransitionViolation(ctx context.Context, siteID, violationID, newStatus, notes, actor string, now time.Time) (ViolationRecord, error)
	// ViolationSnapshotPath returns the stored evidence path, or ErrNotFound when the violation is not in the site.
	ViolationSnapshotPath(ctx context.Context, siteID, violationID string) (string, error)
	// ScanViolations streams every violation of the site, newest first, to fn.
	ScanViolations(ctx context.Context, siteID string, fn func(ViolationRecord)) error
	// ExportViolations returns up to 5000 newest violations matching the filter, with names resolved.
	ExportViolations(ctx context.Context, siteID string, f ViolationExportFilter) ([]ViolationExportRow, error)
}

// ViolationExportFilter bounds an export. StartDate and EndDate are validated date strings.
type ViolationExportFilter struct {
	StartDate, EndDate, CameraID, Type, Status, PersonID string
}

type ViolationExportRow struct {
	ID, PersonID, CameraID, CameraName, SiteID, SiteName string
	Type, SnapshotPath, Status, UpdatedBy, Notes         string
	CreatedAt                                            time.Time
}
