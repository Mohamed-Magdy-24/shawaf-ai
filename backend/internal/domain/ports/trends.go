package ports

import "context"

// WeekTrend is one site-local week (Monday to Sunday) of site-level numbers. Nothing here is per named person.
type WeekTrend struct {
	WeekStart           string // YYYY-MM-DD, the Monday, in the site's time zone
	Alerts, Answered    int
	MedianResponseSec   float64 // 0 when nobody answered that week
	SafetySignals       int
	ConfirmedSignals    int
	OccupiedPersonHours float64 // time people spent inside the drawn zones, summed over zones
	ZoneVisits          int
	GateIn, GateOut     int
}

type TrendStore interface {
	// WeeklyTrends returns the last `weeks` weeks including the current one, oldest first, empty weeks included.
	WeeklyTrends(ctx context.Context, siteID string, weeks int) ([]WeekTrend, string, error)
}
