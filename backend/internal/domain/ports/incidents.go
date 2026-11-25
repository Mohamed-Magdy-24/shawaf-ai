package ports

import (
	"context"
	"errors"
	"time"
)

// ErrNotFound is returned when a requested record does not exist in the caller's site.
var ErrNotFound = errors.New("not found")

type IncidentSighting struct {
	CameraID            string
	FirstSeen, LastSeen time.Time
}

// IncidentInput is a validated incident reported by the worker.
type IncidentInput struct {
	ID           string
	EmployeeID   *string
	MatchScore   float64
	StartedAt    time.Time
	IdentifiedAt *time.Time
	EndedAt      time.Time
	EndReason    string
	Cameras      []string
	ClipPath     string
	Sightings    []IncidentSighting
}

type IncidentSummary struct {
	ID                                   string
	EmployeeID, EmployeeName, Department *string
	MatchScore                           *float64
	StartedAt                            time.Time
	IdentifiedAt, EndedAt                *time.Time
	EndReason                            *string
	Cameras                              []string
	HasClip                              bool
}

type IncidentStop struct {
	CameraID, CameraName string
	FirstSeen, LastSeen  time.Time
}

type IncidentViolation struct {
	ID, Type, CameraID string
	CreatedAt          time.Time
}

type IncidentDetail struct {
	IncidentSummary
	Journey    []IncidentStop
	Violations []IncidentViolation
}

// IncidentStore keeps cross-camera incidents inside one site's tenant scope.
type IncidentStore interface {
	// StoreIncident keeps only cameras of the site and an employee only while face matching is on.
	StoreIncident(ctx context.Context, siteID string, in IncidentInput) error
	ListIncidents(ctx context.Context, siteID string) ([]IncidentSummary, error)
	// GetIncident returns ErrNotFound when the incident is not in the site.
	GetIncident(ctx context.Context, siteID, id string) (IncidentDetail, error)
	// IncidentClipPath returns the stored relative clip path, or "" when none.
	IncidentClipPath(ctx context.Context, siteID, id string) (string, error)
}
