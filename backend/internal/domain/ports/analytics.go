package ports

import (
	"context"
	"time"
)

// ValidViolationMetric reports whether m is a supported report metric ("" means all).
func ValidViolationMetric(m string) bool {
	switch m {
	case "", "all", "open", "resolved", "identified":
		return true
	}
	return false
}

type DailyTypeRow struct {
	Type            string
	Count, Resolved int
	LastAt          time.Time
}

// AnalyticsStore answers report queries inside a site's tenant scope.
type AnalyticsStore interface {
	// DailyViolationStats returns per-day counts for [prevStart, until) keyed by local date (YYYY-MM-DD in tz)
	// and per-type totals for [start, until). metric must pass ValidViolationMetric.
	DailyViolationStats(ctx context.Context, siteID, tz, metric string, prevStart, start, until time.Time) (map[string]int, []DailyTypeRow, error)
}
