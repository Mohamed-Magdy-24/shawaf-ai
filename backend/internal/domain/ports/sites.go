package ports

import (
	"context"
	"errors"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zonerule"
)

// ErrSiteCodeExists is returned when a site code is already taken.
var ErrSiteCodeExists = errors.New("site code already exists")

type SiteRecord struct {
	ID, Name, Location, Code, Timezone string
	IsActive                           bool
}

// SiteStore lists and creates factory sites.
type SiteStore interface {
	ListSites(ctx context.Context) ([]SiteRecord, error)
	CreateSite(ctx context.Context, s SiteRecord) error
	// ListActiveSiteIDs returns the ids of active sites ordered by name.
	ListActiveSiteIDs(ctx context.Context) []string
	// SiteTimezone returns the stored IANA name, or "" when the site is unknown or has none.
	SiteTimezone(ctx context.Context, siteID string) string
	ListZones(ctx context.Context, siteID string) ([]ZoneRow, error)
	// SiteMetricCounts returns the dashboard counters of one site.
	SiteMetricCounts(ctx context.Context, siteID string) (map[string]int, error)
	// ExportEventRows returns up to 1000 newest events as CSV-ready rows (no header).
	ExportEventRows(ctx context.Context, siteID string) ([][]string, error)
	ExportEmployeeRows(ctx context.Context, siteID string) ([][]string, error)
	// SiteName returns the site's name, or "" when unknown.
	SiteName(ctx context.Context, siteID string) string
}

type ZoneRow struct {
	ID, SiteID, CameraID, CameraName, Name, PolygonJSON, RiskType string
	Rule                                                          zonerule.Rule
}

// ZoneRuleReader gives ingestion the rule of the zone an event was raised in.
type ZoneRuleReader interface {
	ZoneRuleByID(ctx context.Context, siteID, zoneID string) (zonerule.Rule, bool, error)
}
