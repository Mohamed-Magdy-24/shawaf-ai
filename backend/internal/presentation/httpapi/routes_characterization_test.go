package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// These tests pin today's routing behaviour so the planned split of the route switch can be checked
// against them. They need no database: they only prove what an anonymous caller gets back.

var siteSubResources = []string{
	"violations", "persons", "dashboard", "retention", "feedback", "shifts", "trends", "response-daily",
	"zone-throughput", "camera-uptime", "response-stats", "safety", "gate-counts", "zone-activity", "ws-ticket",
	"ws-events", "events", "incidents", "cameras", "worker-runtime", "active-streams", "nvrs", "employees",
	"journeys", "identity-settings", "presence", "alerts", "embeddings",
}

func newCharacterizationMux() *http.ServeMux {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mux := http.NewServeMux()
	s.RegisterRoutes(mux)
	return mux
}

func TestSiteSubRoutesRequireAuthentication(t *testing.T) {
	mux := newCharacterizationMux()
	for _, name := range siteSubResources {
		for _, method := range []string{http.MethodGet, http.MethodPost} {
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, httptest.NewRequest(method, "/api/v1/sites/s1/"+name, nil))
			if rec.Code != http.StatusUnauthorized {
				t.Errorf("%s %s: want 401 for an anonymous caller, got %d", method, name, rec.Code)
			}
		}
	}
}

func TestUnknownSiteSubRouteIsNotFound(t *testing.T) {
	mux := newCharacterizationMux()
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/sites/s1/does-not-exist", nil))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("unknown sub-resource: want 404, got %d", rec.Code)
	}
}
