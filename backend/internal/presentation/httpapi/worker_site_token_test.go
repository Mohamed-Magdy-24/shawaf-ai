package httpapi

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// Per-site worker tokens (EDGE_SITE_TOKEN_<site uuid, underscores for
// hyphens>) bind an edge caller to one site's ingestion endpoints. These
// tests drive the real middleware + handler path: a token minted for site A
// must ingest for site A and nothing else, while the global shared token
// keeps its historical any-site reach.

const (
	siteTokenEnvKey = "EDGE_SITE_TOKEN_11111111_1111_4111_8111_111111111111" // learnSiteA
	siteTokenValue  = "site-a-worker-token-0123456789"
)

func siteScopedServer(t *testing.T) *Server {
	t.Helper()
	t.Setenv(siteTokenEnvKey, siteTokenValue)
	return &Server{}
}

func edgePost(s *Server, handler http.HandlerFunc, path, token, body, ip string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
	req.RemoteAddr = ip + ":1234"
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	rec := httptest.NewRecorder()
	s.workerAuthMiddleware(handler)(rec, req)
	return rec
}

func productionBody(siteID string) string {
	win := `"window_start":"2026-12-07T06:00:00Z","window_end":"2026-12-07T07:00:00Z"`
	return `{"site_id":"` + siteID + `",` + win + `,"raw_cakes":1000,"raw_rejects":20,"bags":960,"packing_rejects":20,"cartons_sealed":24,"sku_mix":{"Beef":24}}`
}

func TestPerSiteWorkerTokenScopesProductionIngestion(t *testing.T) {
	s := siteScopedServer(t)
	f := &fakeProduction{}
	s.production = f

	rec := edgePost(s, s.handleEdgeProductionSnapshot, "/api/v1/edge/production-snapshots",
		siteTokenValue, productionBody(learnSiteA), "198.51.100.11")
	if rec.Code != http.StatusOK || f.recorded == nil {
		t.Fatalf("own-site ingestion must be stored, got %d %s", rec.Code, rec.Body.String())
	}

	f2 := &fakeProduction{}
	s.production = f2
	rec = edgePost(s, s.handleEdgeProductionSnapshot, "/api/v1/edge/production-snapshots",
		siteTokenValue, productionBody(learnSiteB), "198.51.100.12")
	if rec.Code != http.StatusForbidden || f2.recorded != nil {
		t.Fatalf("cross-site ingestion with a per-site token must be 403 and store nothing, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestPerSiteWorkerTokenScopesLearningIngestion(t *testing.T) {
	s := siteScopedServer(t)
	f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true, learnSiteB: true}}
	s.learning = f

	rec := edgePost(s, s.handleEdgeLearningReviewItem, "/api/v1/edge/learning-review-items",
		siteTokenValue, ingestBody(t, nil), "198.51.100.21")
	if rec.Code != http.StatusOK || len(f.inserted) != 1 {
		t.Fatalf("own-site review item must be stored, got %d %s", rec.Code, rec.Body.String())
	}

	rec = edgePost(s, s.handleEdgeLearningReviewItem, "/api/v1/edge/learning-review-items",
		siteTokenValue, ingestBody(t, func(p map[string]interface{}) {
			p["id"] = learnItem2
			p["site_id"] = learnSiteB
			p["snapshot_path"] = learnSiteB + "/2026/12/08/" + learnItem2 + ".jpg"
		}), "198.51.100.22")
	if rec.Code != http.StatusForbidden || len(f.inserted) != 1 {
		t.Fatalf("cross-site review item with a per-site token must be 403 and store nothing, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestPerSiteWorkerTokenIsAServiceTokenOnOperatorRoutes(t *testing.T) {
	s := siteScopedServer(t)
	h := s.authMiddleware(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) })
	req := httptest.NewRequest(http.MethodGet, "/api/v1/violations", nil)
	req.Header.Set("Authorization", "Bearer "+siteTokenValue)
	rec := httptest.NewRecorder()
	h(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("a per-site worker token on an operator route must be 403, got %d", rec.Code)
	}
}

func TestGlobalWorkerTokenKeepsAnySiteReach(t *testing.T) {
	s := &Server{sharedToken: "global-worker-token-0123456789"}
	f := &fakeProduction{}
	s.production = f
	rec := edgePost(s, s.handleEdgeProductionSnapshot, "/api/v1/edge/production-snapshots",
		"global-worker-token-0123456789", productionBody(learnSiteB), "198.51.100.31")
	if rec.Code != http.StatusOK || f.recorded == nil {
		t.Fatalf("the global token must keep ingesting for any site, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestMatchWorkerTokenBindings(t *testing.T) {
	s := siteScopedServer(t)
	if bound, ok := s.matchWorkerToken(siteTokenValue); !ok || bound != learnSiteA {
		t.Fatalf("per-site token must bind to its site, got %q %v", bound, ok)
	}
	s.sharedToken = "global-worker-token-0123456789"
	if bound, ok := s.matchWorkerToken("global-worker-token-0123456789"); !ok || bound != "" {
		t.Fatalf("global token must match unbound, got %q %v", bound, ok)
	}
	if _, ok := s.matchWorkerToken("not-a-token"); ok {
		t.Fatal("an unknown value must not match any worker token")
	}
}
