package ports

import (
	"context"
	"time"
)

// ZoneInterval is one stretch of time during which somebody was inside a zone. Zone level only: no person is named.
type ZoneInterval struct {
	ID            string
	StartedAt     time.Time
	EndedAt       time.Time
	PeakPeople    int
	PersonSeconds float64
	Visits        int
	Closed        bool
}

// ZoneActivitySummary is what a zone did inside a time window.
type ZoneActivitySummary struct {
	ZoneID, ZoneName, CameraID string
	OccupiedSeconds            float64
	PersonSeconds              float64
	Visits                     int
	PeakPeople                 int
	Intervals                  int
	LastActive                 *time.Time
}

// ZoneActivityStore keeps zone occupancy inside one site's tenant scope.
type ZoneActivityStore interface {
	// RecordZoneActivity upserts intervals by id, so a running interval can be reported again as it grows.
	// It returns ErrNotFound when the camera or zone is not in the site.
	RecordZoneActivity(ctx context.Context, siteID, cameraID, zoneID string, in []ZoneInterval) error
	// ZoneActivity sums intervals that overlap [from, to), clipped to the window.
	ZoneActivity(ctx context.Context, siteID string, from, to time.Time) ([]ZoneActivitySummary, error)
}
