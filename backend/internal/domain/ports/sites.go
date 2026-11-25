package ports

import (
	"context"
	"errors"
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
}
