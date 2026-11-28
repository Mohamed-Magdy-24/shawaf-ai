package ports

import (
	"context"
	"time"
)

// Allowed ranges and defaults for the two matching times. One place, used by the API and the store.
const (
	DefaultReidWindowSec  = 600
	MinReidWindowSec      = 30
	MaxReidWindowSec      = 86400
	DefaultTrackHoldMs    = 1500
	MinTrackHoldMs        = 500
	MaxTrackHoldMs        = 10000
	DefaultIdTailSec      = 10
	MinIdTailSec          = 1
	MaxIdTailSec          = 300
	DefaultIncidentCapSec = 3600
	MinIncidentCapSec     = 30
	MaxIncidentCapSec     = 21600
)

// IdentitySettings are the per-site admin switches for face matching and cross-camera
// linking. Both default to off, and a site with no stored row reads as both off.
type IdentitySettings struct {
	FaceMatching       bool
	CrossCameraLinking bool
	// ReidWindowSec is how long after leaving a camera a person can still be matched on another one.
	ReidWindowSec int
	// TrackHoldMs is how long a person can vanish on one camera and keep the same id.
	TrackHoldMs int
	// IdTailSec is how long recording continues after the person is identified.
	IdTailSec int
	// IncidentCapSec stops recording even when nobody was identified.
	IncidentCapSec int
	UpdatedBy      string
	UpdatedAt      time.Time
}

// IdentitySettingsStore persists the switches. Implementations must enforce site isolation.
type IdentitySettingsStore interface {
	GetIdentitySettings(ctx context.Context, siteID string) (IdentitySettings, error)
	SaveIdentitySettings(ctx context.Context, siteID string, s IdentitySettings, updatedBy string) error
	// OperatorDisplayName returns the display name, or the username when none is set. Empty when unknown.
	OperatorDisplayName(ctx context.Context, operatorID string) string
}
