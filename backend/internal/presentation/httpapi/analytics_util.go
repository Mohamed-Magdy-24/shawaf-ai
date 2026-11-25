package httpapi

import (
	"context"
	"encoding/json"
	"time"
)

func mustJSON(value interface{}) []byte { data, _ := json.Marshal(value); return data }

// siteLocation returns the site's configured timezone, or UTC when the site
// has none or the stored name is not a valid IANA zone.
func (s *Server) siteLocation(ctx context.Context, siteID string) *time.Location {
	tz := ""
	if s.siteStore != nil {
		tz = s.siteStore.SiteTimezone(ctx, siteID)
	}
	if tz == "" {
		return time.UTC
	}
	loc, err := time.LoadLocation(tz)
	if err != nil {
		return time.UTC
	}
	return loc
}

// validDateParam accepts an empty value (no filter) or a real calendar day as YYYY-MM-DD.
func validDateParam(v string) bool {
	if v == "" {
		return true
	}
	_, err := time.Parse("2006-01-02", v)
	return err == nil
}
