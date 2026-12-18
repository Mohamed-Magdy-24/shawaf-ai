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
	"journeys", "identity-settings", "presence", "alerts", "embeddings", "zones-v2", "doors",
	"person-registry", "person-reports",
	"person-tracking",
	"teaching", "assistant",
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

// "analytics" only answers on its named children (daily, dashboard); the bare resource is not a route.
func TestSiteAnalyticsRoutes(t *testing.T) {
	mux := newCharacterizationMux()
	for path, want := range map[string]int{
		"/api/v1/sites/s1/analytics/daily":     http.StatusUnauthorized,
		"/api/v1/sites/s1/analytics/dashboard": http.StatusUnauthorized,
		"/api/v1/sites/s1/analytics":           http.StatusNotFound,
		"/api/v1/sites/s1/analytics/unknown":   http.StatusNotFound,
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != want {
			t.Errorf("GET %s: want %d, got %d", path, want, rec.Code)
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

// Top-level routes that sit behind the user session must answer an anonymous caller with 401, whatever the
// method. These are the routes the route switch does not cover, so a new route that forgets authMiddleware
// shows up here.
func TestTopLevelRoutesRequireAuthentication(t *testing.T) {
	mux := newCharacterizationMux()
	paths := []string{
		"/metrics",
		"/api/v1/admin/accounts",
		"/api/v1/auth/logout",
		"/api/v1/sites",
		"/api/v1/cameras",
		"/api/v1/audit",
		"/api/v1/security/summary",
		"/api/v1/production/summary",
		"/api/v1/learning/review-queue",
		"/api/v1/learning/review-queue/x/decision",
		"/api/v1/learning/review-queue/x/snapshot",
		"/api/v1/learning/model-status",
		"/api/v1/zones",
		"/api/v1/dashboard/metrics",
		"/api/v1/analytics/dashboard",
		"/api/v1/reports/export",
		"/api/v1/persons/p1",
		"/api/v1/violations",
		"/api/v1/violations/v1",
		"/api/v1/violations/v1/media-ticket",
		"/api/v1/events",
		"/api/v1/alerts/inbox",
		"/api/v1/alerts/actions",
		"/api/v1/webrtc/sdp",
		"/api/v1/ws-ticket",
	}
	for _, path := range paths {
		for _, method := range []string{http.MethodGet, http.MethodPost} {
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, httptest.NewRequest(method, path, nil))
			if rec.Code != http.StatusUnauthorized {
				t.Errorf("%s %s: want 401 for an anonymous caller, got %d", method, path, rec.Code)
			}
		}
	}
}

// Edge worker routes accept only the service token. Without an Authorization header they answer 401.
func TestEdgeRoutesRequireWorkerToken(t *testing.T) {
	mux := newCharacterizationMux()
	for _, path := range []string{
		"/api/v1/edge/events",
		"/api/v1/edge/zone-activity",
		"/api/v1/edge/safety-rules",
		"/api/v1/edge/safety-capabilities",
		"/api/v1/edge/safety-signals",
		"/api/v1/edge/gate-line",
		"/api/v1/edge/keep-clear",
		"/api/v1/edge/gate-crossings",
		"/api/v1/edge/production-snapshots",
		"/api/v1/edge/learning-review-items",
		"/api/v1/edge/learning/drift-flags",
		"/api/v1/edge/learning/retrain-check",
		"/api/v1/edge/learning/retrain-jobs/x/claim",
		"/api/v1/edge/learning/gate-evaluations",
		"/api/v1/edge/learning/rollback-check",
		"/api/v1/edge/person-registry",
		"/api/v1/edge/track-designations",
		"/api/v1/edge/track-sightings",
		"/api/v1/edge/zones-v2",
		"/api/v1/edge/heatmap",
		"/api/v1/edge/heartbeat",
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, path, nil))
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("POST %s without a service token: want 401, got %d", path, rec.Code)
		}
	}
}

// "production" only answers on its named child (summary); the bare resource is not a route.
func TestSiteProductionRoutes(t *testing.T) {
	mux := newCharacterizationMux()
	for path, want := range map[string]int{
		"/api/v1/sites/s1/production/summary": http.StatusUnauthorized,
		"/api/v1/sites/s1/production":         http.StatusNotFound,
		"/api/v1/sites/s1/production/unknown": http.StatusNotFound,
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != want {
			t.Errorf("GET %s: want %d, got %d", path, want, rec.Code)
		}
	}
}

// The learning routes answer only on their named paths: the queue, a queue
// item's decision and snapshot, and the model status. Anything else under
// the learning prefix is not a route.
func TestLearningRoutes(t *testing.T) {
	mux := newCharacterizationMux()
	for path, want := range map[string]int{
		"/api/v1/learning/review-queue":            http.StatusUnauthorized,
		"/api/v1/learning/review-queue/x/decision": http.StatusUnauthorized,
		"/api/v1/learning/review-queue/x/snapshot": http.StatusUnauthorized,
		"/api/v1/learning/model-status":            http.StatusUnauthorized,
		"/api/v1/learning/retrain-jobs":            http.StatusUnauthorized,
		"/api/v1/learning/models/promote":          http.StatusUnauthorized,
		"/api/v1/learning/models/rollback":         http.StatusUnauthorized,
		"/api/v1/learning/unknown":                 http.StatusNotFound,
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != want {
			t.Errorf("GET %s: want %d, got %d", path, want, rec.Code)
		}
	}
}

// Media tickets change exactly one thing for an anonymous caller: a GET for
// a violation clip/snapshot that carries a media_ticket parameter is let
// through the Bearer gate and answered by the handler's ticket validation
// (404 for any value that is not a live ticket for that asset). Everything
// else — the same routes without the parameter, the parameter on any other
// action or method — still answers 401 like any anonymous request.
func TestMediaTicketGateCharacterization(t *testing.T) {
	mux := newCharacterizationMux()
	const id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
	for path, want := range map[string]int{
		"/api/v1/violations/" + id + "/clip?media_ticket=bogus":        http.StatusNotFound,
		"/api/v1/violations/" + id + "/snapshot?media_ticket=bogus":    http.StatusNotFound,
		"/api/v1/violations/" + id + "/clip":                           http.StatusUnauthorized,
		"/api/v1/violations/" + id + "/snapshot":                       http.StatusUnauthorized,
		"/api/v1/violations/" + id + "?media_ticket=bogus":             http.StatusUnauthorized,
		"/api/v1/violations/" + id + "/acknowledge?media_ticket=bogus": http.StatusUnauthorized,
		"/api/v1/events?media_ticket=bogus":                            http.StatusUnauthorized,
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != want {
			t.Errorf("GET %s: want %d, got %d", path, want, rec.Code)
		}
	}
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+id+"/clip?media_ticket=bogus", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("POST clip with a media ticket: want 401 (gate is GET/HEAD only), got %d", rec.Code)
	}
}

// The login route accepts POST only, and the WebSocket route refuses a connection without a ticket.
func TestLoginAndWebSocketRouteBehaviour(t *testing.T) {
	mux := newCharacterizationMux()

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/auth/login", nil))
	if rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("GET /api/v1/auth/login: want 405, got %d", rec.Code)
	}

	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/ws", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("GET /api/v1/ws without a ticket: want 401, got %d", rec.Code)
	}

	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/sites/s1/ws-events", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("GET /api/v1/sites/s1/ws-events without a ticket: want 401, got %d", rec.Code)
	}
}

// "agent" only answers on its named child (query); the bare resource is not a route.
func TestSiteAgentRoutes(t *testing.T) {
	mux := newCharacterizationMux()
	for path, want := range map[string]int{
		"/api/v1/sites/s1/agent/query":   http.StatusUnauthorized,
		"/api/v1/sites/s1/agent":         http.StatusNotFound,
		"/api/v1/sites/s1/agent/unknown": http.StatusNotFound,
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != want {
			t.Errorf("GET %s: want %d, got %d", path, want, rec.Code)
		}
	}
}
