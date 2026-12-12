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
	// What the person was doing and where: the zone and rule as they were when it happened, and who was seen.
	ZoneID, ZoneName, RuleText, PersonName, Department string
	// Role-rule snapshot as it was when it happened (migration 00040);
	// empty/nil on legacy rows that carry none of it.
	RoleName, RuleCode, IdentityStatus string
	VisitID                            *string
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
	// OpenViolationPersonIDs returns the employee ids that have at least one violation a supervisor has not closed
	// (status NEW or ACKNOWLEDGED) in the site.
	OpenViolationPersonIDs(ctx context.Context, siteID string) (map[string]bool, error)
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
	ZoneName, RuleText, PersonName, Department           string
}

// ViolationAggregateQuery names the windows the analytics dashboard needs, so the database
// does the counting instead of the server reading every row.
type ViolationAggregateQuery struct {
	TimeZone                          string // IANA name for "today", hourly and daily buckets
	TodayStart, WeekStart, MonthStart time.Time
	WeekStartForOffenders             time.Time
	CustomFrom, CustomTo              time.Time // zero when no custom range
	CustomHourly                      bool      // hour buckets (range <= 48h) instead of day buckets; labels are UTC
}

// OffenderCount is one person's violation counts.
type OffenderCount struct{ Total, InWindow int }

// ViolationAggregate is the counted result for one site.
type ViolationAggregate struct {
	Total, Today, Week, Month int
	Hourly                    map[int]int    // site-local hour -> count, today only
	Daily                     map[string]int // site-local YYYY-MM-DD -> count, last 30 days
	Custom                    map[string]int // UTC bucket label -> count
	Status, Type, Camera      map[string]int
	Offenders                 map[string]OffenderCount // "unidentified" when no person
}

// ViolationAggregator counts violations in SQL.
type ViolationAggregator interface {
	AggregateViolations(ctx context.Context, siteID string, q ViolationAggregateQuery) (ViolationAggregate, error)
	// RecentViolations returns the newest violations of the site, at most limit.
	RecentViolations(ctx context.Context, siteID string, limit int) ([]ViolationRecord, error)
}
