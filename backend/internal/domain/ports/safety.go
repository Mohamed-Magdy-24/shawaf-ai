package ports

import (
	"context"
	"time"
)

type SafetySignal struct {
	ID         string
	CameraID   string
	Kind       string
	OccurredAt time.Time
	Status     string
	ReviewedAt *time.Time
	ReviewedBy string
}

// SafetyStore keeps which safety rules a site switched on and the signals raised. Signals name no person.
type SafetyStore interface {
	// EnabledRules returns rule key -> enabled for the rules the site has set (absent means off).
	EnabledRules(ctx context.Context, siteID string) (map[string]bool, error)
	SetRule(ctx context.Context, siteID, rule string, enabled bool) error
	// RecordSignal returns ErrNotFound when the camera is not in the site.
	RecordSignal(ctx context.Context, siteID string, s SafetySignal) error
	// ListSignals returns the newest first. status "" means all.
	ListSignals(ctx context.Context, siteID, status string, limit int) ([]SafetySignal, error)
	// ReviewSignal sets confirmed or dismissed. ErrNotFound when the signal is not in the site.
	ReviewSignal(ctx context.Context, siteID, id, status, by string) error
}
