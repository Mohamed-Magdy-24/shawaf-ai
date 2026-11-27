package ports

import (
	"context"
	"time"
)

const (
	HeatGridW = 32
	HeatGridH = 18
)

type HeatCell struct {
	X, Y int
	Hits int64
}

// HeatmapStore keeps where people stood in a camera's picture. Places only, never people.
type HeatmapStore interface {
	// RecordHeat adds counts to the hour bucket. ErrNotFound when the camera is not in the site.
	RecordHeat(ctx context.Context, siteID, cameraID string, bucket time.Time, cells []HeatCell) error
	// Heatmap sums the cells over [from, to).
	Heatmap(ctx context.Context, siteID, cameraID string, from, to time.Time) ([]HeatCell, error)
}
