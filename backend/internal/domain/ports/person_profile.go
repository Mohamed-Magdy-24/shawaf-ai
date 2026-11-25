package ports

import (
	"context"
	"time"
)

type PersonBasics struct{ FullName, Department, PhotoRelPath string }

type PersonViolationRow struct {
	ID, SiteID, SiteName, CameraID, CameraName   string
	Type, Status, SnapshotPath, UpdatedBy, Notes string
	CreatedAt                                    time.Time
}

// PersonProfileStore reads what one person (or the unidentified bucket) did, per site.
type PersonProfileStore interface {
	// FindPerson returns found=false when the employee is not in that site.
	FindPerson(ctx context.Context, siteID, personID string) (PersonBasics, bool)
	// ListPersonViolations returns up to 200 newest violations. personID "unidentified" selects those with no person.
	ListPersonViolations(ctx context.Context, siteID, personID string) []PersonViolationRow
}
