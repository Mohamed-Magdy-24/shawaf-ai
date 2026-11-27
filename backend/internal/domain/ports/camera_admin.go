package ports

import (
	"context"
	"time"
)

type CameraHealthRow struct {
	CameraID, SiteID, Name, Status string
	FPSTarget                      int
	Online                         bool
	FPSDecoded                     float64
	LastHeartbeat                  *time.Time
}

type CameraBeat struct {
	Online        bool
	FPS           float64
	LastHeartbeat time.Time
}

// CameraAdminStore lists, edits and removes cameras of one site.
type CameraAdminStore interface {
	ListCameraHealth(ctx context.Context, siteID string) ([]CameraHealthRow, error)
	// CameraHeartbeat returns ok=false when the camera has no health row.
	CameraHeartbeat(ctx context.Context, siteID, cameraID string) (CameraBeat, bool)
	// DeleteCamera returns the number of rows removed. Zones and health follow by cascade; events, violations and audit stay.
	DeleteCamera(ctx context.Context, siteID, cameraID string) (int64, error)
	// UpdateCamera changes only the non-nil fields and returns the number of rows matched.
	UpdateCamera(ctx context.Context, siteID, cameraID string, name *string, fpsTarget *int, encryptedURL *string) (int64, error)
	CameraExists(ctx context.Context, siteID, cameraID string) (bool, error)
	// GetZone returns the newest zone of that risk type, or found=false when none is drawn.
	GetZone(ctx context.Context, siteID, cameraID, riskType string) (geojson []byte, zoneID string, found bool, err error)
	SaveZone(ctx context.Context, siteID, zoneID, cameraID, riskType string, geojson []byte) error
	DeleteZone(ctx context.Context, siteID, cameraID, riskType string) error
	// DeleteNVR refuses (inUse > 0, nothing deleted) while cameras still point at it.
	DeleteNVR(ctx context.Context, siteID, nvrID string) (inUse int, deleted int64, err error)
	// CameraStreamURL returns the stored (encrypted) stream URL, or ErrNotFound.
	CameraStreamURL(ctx context.Context, siteID, cameraID string) (string, error)
	// SetInferenceDesired records whether the operator wants this camera analysed. A worker restart
	// then restores exactly the cameras that were on.
	SetInferenceDesired(ctx context.Context, siteID, cameraID string, desired bool) error
	// ListDesiredCameras returns the cameras of a site the operator left running.
	ListDesiredCameras(ctx context.Context, siteID string) ([]string, error)
	// CameraUptime lists the site's cameras with Online nil when no heartbeat arrived in the last 60 seconds.
	CameraUptime(ctx context.Context, siteID string) ([]CameraUptimeRow, error)
}

type CameraUptimeRow struct {
	CameraID, Name string
	Online         *bool
}
