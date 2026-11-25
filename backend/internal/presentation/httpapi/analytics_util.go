package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

func mustJSON(value interface{}) []byte { data, _ := json.Marshal(value); return data }

// siteLocation returns the site's configured timezone, or UTC when the site
// has none or the stored name is not a valid IANA zone.
func (s *Server) siteLocation(ctx context.Context, siteID string) *time.Location {
	var tz sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT timezone FROM sites WHERE id = $1`, siteID).Scan(&tz); err != nil || !tz.Valid || tz.String == "" {
		return time.UTC
	}
	loc, err := time.LoadLocation(tz.String)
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
