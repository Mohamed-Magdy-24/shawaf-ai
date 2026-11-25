package httpapi

import (
	"context"
	"database/sql"
	"net/http"
)

// withSiteTx executes a transaction with app.site_id RLS context set
func (s *Server) withSiteTx(ctx context.Context, siteID string, fn func(tx *sql.Tx) error) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if siteID != "" && siteID != "ALL" {
		if _, err := tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", siteID); err != nil {
			return err
		}
	}

	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}

// violationLookupSites returns only the sites the caller may access, so a violation id
// is never looked up (or its existence revealed) in a site the caller is not allowed to see.
// Admins get every active site; other operators get the intersection of their claims
// with the active sites. A violation in another site is reported as not found.
func (s *Server) violationLookupSites(r *http.Request) []string {
	active := s.getActiveSiteIDs(r.Context())
	var out []string
	for _, sid := range active {
		if s.AuthorizeSiteAccess(r, sid) == nil {
			out = append(out, sid)
		}
	}
	return out
}

// getActiveSiteIDs returns the list of active site IDs in the system
func (s *Server) getActiveSiteIDs(ctx context.Context) []string {
	if s.db == nil {
		return []string{}
	}
	var sites []string
	rows, err := s.db.QueryContext(ctx, "SELECT id FROM sites WHERE is_active = true ORDER BY name")
	if err == nil {
		defer rows.Close()
		for rows.Next() {
			var sid string
			if err := rows.Scan(&sid); err == nil {
				sites = append(sites, sid)
			}
		}
	}
	return sites
}
