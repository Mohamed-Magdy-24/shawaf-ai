package ports

import (
	"context"
	"time"
)

// IdentitySettings are the per-site admin switches for face matching and cross-camera
// linking. Both default to off, and a site with no stored row reads as both off.
type IdentitySettings struct {
	FaceMatching       bool
	CrossCameraLinking bool
	UpdatedBy          string
	UpdatedAt          time.Time
}

// IdentitySettingsStore persists the switches. Implementations must enforce site isolation.
type IdentitySettingsStore interface {
	GetIdentitySettings(ctx context.Context, siteID string) (IdentitySettings, error)
	SaveIdentitySettings(ctx context.Context, siteID string, faceMatching, crossCamera bool, updatedBy string) error
	// OperatorDisplayName returns the display name, or the username when none is set. Empty when unknown.
	OperatorDisplayName(ctx context.Context, operatorID string) string
}
