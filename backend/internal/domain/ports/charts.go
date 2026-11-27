package ports

import "context"

// ResponseDay is one site-local day of alert handling. Nothing here names a person.
type ResponseDay struct {
	Day              string // YYYY-MM-DD in the site's time zone
	Alerts           int
	Answered         int     // acknowledged or resolved
	Closed           int     // resolved
	MedianAnswerSec  float64 // alert raised to first acknowledged or resolved; 0 when none answered
	MedianCloseSec   float64 // alert raised to resolved; 0 when none closed
	SlowestAnswerSec float64
}

// ZoneDay is what one zone did on one site-local day. Seconds and visits are attributed to the day the stretch began.
type ZoneDay struct {
	ZoneID, ZoneName string
	Day              string
	Visits           int
	OccupiedSeconds  float64
	PersonSeconds    float64
}

type ChartStore interface {
	// ResponseDaily returns the last `days` days including today, oldest first, empty days included.
	ResponseDaily(ctx context.Context, siteID string, days int) ([]ResponseDay, string, error)
	// ZoneDaily returns one row per zone and day that had activity in the last `days` days, plus every zone of the site
	// (as rows with an empty Day) so a quiet zone still shows. Oldest day first.
	ZoneDaily(ctx context.Context, siteID string, days int) ([]ZoneDay, string, error)
}
