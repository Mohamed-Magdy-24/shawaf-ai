package ports

import (
	"context"
	"time"
)

// HourCount is the number of violations raised in one hour.
type HourCount struct {
	Start time.Time
	Count int
}

// CameraCount is violations raised on one camera.
type CameraCount struct {
	CameraID string
	Count    int
}

// ResponseStats answers "how fast do we react": counts and time-to-first-answer of violations raised in a window.
type ResponseStats struct {
	Total, Answered, Unanswered int
	// Seconds from raised to the first person acting on it (acknowledged or resolved). Zero when nobody has answered yet.
	MedianSec, SlowestSec float64
	// Unanswered violations older than one hour.
	Overdue  int
	Timezone string // the site's timezone name
	Hours    []HourCount
	Cameras  []CameraCount
}

type ResponseStatsStore interface {
	ResponseStats(ctx context.Context, siteID string, from, to time.Time) (ResponseStats, error)
}
