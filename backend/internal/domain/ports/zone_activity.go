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

// ZoneHourly is how long a zone was occupied during one hour of the day, summed over the window (site-local time).
type ZoneHourly struct {
	ZoneID, ZoneName string
	Hour             int // 0-23 in the site's timezone
	OccupiedSeconds  float64
	Visits           int
}

// ZoneSpan is one stored occupied interval of a zone.
type ZoneSpan struct {
	ZoneID, ZoneName string
	Start, End       time.Time
}

// ZoneSpanSet is every zone of the site (even unused ones), the intervals in the window, and the site's timezone name.
type ZoneSpanSet struct {
	Zones    []ZoneSpan // ZoneID and ZoneName only
	Spans    []ZoneSpan
	Timezone string
}

// ZoneActivityStore keeps zone occupancy inside one site's tenant scope.
type ZoneActivityStore interface {
	// RecordZoneActivity upserts intervals by id, so a running interval can be reported again as it grows.
	// It returns ErrNotFound when the camera or zone is not in the site.
	RecordZoneActivity(ctx context.Context, siteID, cameraID, zoneID string, in []ZoneInterval) error
	// ZoneActivity sums intervals that overlap [from, to), clipped to the window.
	ZoneActivity(ctx context.Context, siteID string, from, to time.Time) ([]ZoneActivitySummary, error)
	// ZoneSpans returns the stored intervals that overlap the window, and the site's timezone name.
	ZoneSpans(ctx context.Context, siteID string, from, to time.Time) (ZoneSpanSet, error)
	// ZoneActivityHourly splits occupied time across the hours of the day, in the site's own timezone.
	ZoneActivityHourly(ctx context.Context, siteID string, from, to time.Time) ([]ZoneHourly, string, error)
}
