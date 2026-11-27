package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestNarrowSitesDropsSitesRemovedFromOperator(t *testing.T) {
	got := narrowSites([]string{"A", "b", "C"}, []string{"a", "C"})
	if len(got) != 2 || got[0] != "A" || got[1] != "C" {
		t.Fatalf("got %v", got)
	}
	if len(narrowSites([]string{"A"}, nil)) != 0 {
		t.Fatal("no live sites must leave no sites")
	}
}

// A token minted while the operator had a site must lose that site as soon as the database
// no longer lists it, without waiting for the token to expire.
func TestRemovedSiteIsDeniedWithAnOldToken(t *testing.T) {
	s, id, _, auth := rotationSetup(t)
	db := getTestDB(t)
	t.Cleanup(func() { db.Close() })
	sites, _ := auth["site_ids"].([]interface{})
	if len(sites) == 0 {
		t.Skip("no site available")
	}
	site, _ := sites[0].(string)
	tok, _ := auth["token"].(string)
	if _, e := db.Exec(`UPDATE operators SET allowed_sites=ARRAY[$1]::uuid[] WHERE id=$2`, site, id); e != nil {
		t.Fatal(e)
	}
	seen := func() []string {
		var ids []string
		h := s.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
			ids = r.Context().Value("user_claims").(*UserClaims).SiteIDs
		})
		req := httptest.NewRequest("GET", "/", nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		h(httptest.NewRecorder(), req)
		return ids
	}
	if got := seen(); len(got) != 1 {
		t.Fatalf("site must be kept while allowed, got %v (auth %v)", got, auth["site_ids"])
	}
	if _, e := db.Exec(`UPDATE operators SET allowed_sites='{}' WHERE id=$1`, id); e != nil {
		t.Fatal(e)
	}
	if got := seen(); len(got) != 0 {
		t.Fatalf("removed site must be dropped on the next request, got %v", got)
	}
}

func TestEvidenceRouteRejectsNonUUIDIdWithoutQuerying(t *testing.T) {
	s := &Server{}
	w := httptest.NewRecorder()
	s.serveViolationEvidence(w, httptest.NewRequest("GET", "/", nil), "x'; drop table violations;--", false)
	if w.Code != 404 {
		t.Fatalf("got %d", w.Code)
	}
}
