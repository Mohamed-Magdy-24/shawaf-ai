package httpapi

import (
	"context"
	"net/http"
)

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
	if s.siteStore == nil {
		return []string{}
	}
	return s.siteStore.ListActiveSiteIDs(ctx)
}
