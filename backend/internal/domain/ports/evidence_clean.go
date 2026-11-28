package ports

import (
	"context"
	"time"
)

// CleanedEvidence says what a clean removed from the database and which evidence files the removed
// rows pointed at. The caller deletes those files after the transaction has committed.
type CleanedEvidence struct {
	Violations int
	Events     int
	Incidents  int
	// Files are evidence paths relative to the site's evidence folder (snapshots, clips).
	Files []string
}

// EvidenceCleaner removes test or unwanted violations together with the rows that only exist for
// them. It never touches audit logs, accounts, cameras or employees.
type EvidenceCleaner interface {
	// DeleteViolation removes one violation, its stored event and, when no other violation uses
	// it, its incident. found=false means the violation is not in that site.
	DeleteViolation(ctx context.Context, siteID, violationID string) (out CleanedEvidence, found bool, err error)
	// CleanViolations removes every violation of the site, or only those created before olderThan
	// when it is non-zero, with their stored events and the incidents left without a violation.
	CleanViolations(ctx context.Context, siteID string, olderThan time.Time) (CleanedEvidence, error)
}
