package httpapi

import (
	"context"
	"encoding/json"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/lib/pq"
)

type routeCase struct{ method, path string }

// siteRoutes lists every route family under /api/v1/sites/{site}/ that the router dispatches.
func siteRoutes(site string) []routeCase {
	p := "/api/v1/sites/" + site
	id := uuid.NewString()
	return []routeCase{
		{"GET", p + "/violations"}, {"POST", p + "/violations/" + id + "/acknowledge"},
		{"POST", p + "/violations/" + id + "/feedback"}, {"GET", p + "/feedback/summary"},
		{"GET", p + "/analytics/daily"}, {"GET", p + "/analytics/dashboard"},
		{"GET", p + "/persons/" + id}, {"GET", p + "/dashboard"}, {"GET", p + "/events"},
		{"GET", p + "/events/export"}, {"POST", p + "/ws-ticket"},
		{"GET", p + "/incidents"}, {"GET", p + "/journeys"}, {"GET", p + "/presence"},
		{"GET", p + "/identity-settings"}, {"PUT", p + "/identity-settings"},
		{"GET", p + "/cameras"}, {"POST", p + "/cameras"}, {"PUT", p + "/cameras/cam1"}, {"DELETE", p + "/cameras/cam1"},
		{"POST", p + "/cameras/cam1/inference"}, {"GET", p + "/cameras/cam1/zone"}, {"PUT", p + "/cameras/cam1/zone"},
		{"GET", p + "/cameras/cam1/detections"}, {"POST", p + "/cameras/test-connection"}, {"POST", p + "/cameras/onvif-discover"},
		{"POST", p + "/cameras/cam1/webrtc/offer"},
		{"GET", p + "/worker-runtime"}, {"GET", p + "/active-streams"},
		{"GET", p + "/nvrs"}, {"POST", p + "/nvrs"}, {"DELETE", p + "/nvrs/nvr1"},
		{"GET", p + "/employees"}, {"POST", p + "/employees"}, {"GET", p + "/employees/export"},
		{"POST", p + "/employees/import"}, {"GET", p + "/employees/import-template"},
		{"GET", p + "/employees/emp1"}, {"PUT", p + "/employees/emp1"}, {"DELETE", p + "/employees/emp1"},
		{"POST", p + "/employees/emp1/photos"}, {"GET", p + "/employees/emp1/photos/" + id}, {"DELETE", p + "/employees/emp1/photos/" + id},
		{"GET", p + "/alerts"}, {"GET", p + "/embeddings"},
		// zone timers, shifts, heatmap, gate counts, safety signals, response numbers
		{"GET", p + "/zone-activity"}, {"GET", p + "/zone-activity/hourly"}, {"GET", p + "/zone-activity/shifts"},
		{"GET", p + "/shifts"}, {"PUT", p + "/shifts"}, {"GET", p + "/cameras/cam1/heatmap"},
		{"GET", p + "/cameras/cam1/gate-line"}, {"PUT", p + "/cameras/cam1/gate-line"}, {"DELETE", p + "/cameras/cam1/gate-line"},
		{"GET", p + "/cameras/cam1/keep-clear"}, {"PUT", p + "/cameras/cam1/keep-clear"}, {"DELETE", p + "/cameras/cam1/keep-clear"},
		{"GET", p + "/gate-counts"}, {"GET", p + "/response-stats"}, {"GET", p + "/camera-uptime"}, {"GET", p + "/trends"}, {"GET", p + "/response-daily"}, {"GET", p + "/zone-throughput"},
		{"GET", p + "/safety/rules"}, {"PUT", p + "/safety/rules/fall"}, {"GET", p + "/safety/signals"},
		{"POST", p + "/safety/signals/" + id + "/review"},
		// production summary, floor zones and doors (Zone Engine v2), camera calibration
		{"GET", p + "/production/summary"},
		{"GET", p + "/zones-v2"}, {"POST", p + "/zones-v2"}, {"GET", p + "/zones-v2/z1"}, {"PUT", p + "/zones-v2/z1"}, {"DELETE", p + "/zones-v2/z1"},
		{"GET", p + "/doors"}, {"POST", p + "/doors"}, {"GET", p + "/doors/d1"}, {"PUT", p + "/doors/d1"}, {"DELETE", p + "/doors/d1"},
		{"GET", p + "/cameras/cam1/calibration"}, {"PUT", p + "/cameras/cam1/calibration"}, {"DELETE", p + "/cameras/cam1/calibration"},
		// governed person registry and the monthly person report
		{"GET", p + "/person-registry"}, {"POST", p + "/person-registry"},
		{"GET", p + "/person-registry/" + id}, {"PATCH", p + "/person-registry/" + id},
		{"GET", p + "/person-registry/" + id + "/dwell"},
		{"POST", p + "/person-registry/" + id + "/violations/" + id + "/link"},
		{"POST", p + "/person-registry/" + id + "/violations/" + id + "/unlink"},
		{"GET", p + "/person-reports/monthly"}, {"GET", p + "/person-reports/monthly/export"},
		{"GET", p + "/person-registry/" + id + "/track"}, {"POST", p + "/person-registry/" + id + "/track"},
		{"DELETE", p + "/person-registry/" + id + "/track"},
		{"GET", p + "/person-tracking"}, {"POST", p + "/person-tracking"}, {"DELETE", p + "/person-tracking"},
		// role-based rules: roles, matrix, settings, unknown alerts, visits
		{"GET", p + "/person-roles"}, {"POST", p + "/person-roles"},
		{"PATCH", p + "/person-roles/" + id}, {"DELETE", p + "/person-roles/" + id},
		{"GET", p + "/person-roles/" + id + "/rules"}, {"PUT", p + "/person-roles/" + id + "/rules"},
		{"GET", p + "/role-rules/settings"}, {"PUT", p + "/role-rules/settings"},
		{"GET", p + "/role-rules/shadow-summary"},
		{"GET", p + "/unknown-alerts"}, {"GET", p + "/unknown-alerts/" + id},
		{"POST", p + "/unknown-alerts/" + id + "/enroll"},
		{"POST", p + "/unknown-alerts/" + id + "/visit"},
		{"POST", p + "/unknown-alerts/" + id + "/dismiss"},
		{"GET", p + "/visits"}, {"POST", p + "/visits"},
		{"POST", p + "/visits/" + id + "/end"},
		// teaching classes/examples/assignments, assistant chat, monitoring agent
		{"GET", p + "/teaching/classes"}, {"POST", p + "/teaching/classes"},
		{"PATCH", p + "/teaching/classes/" + id}, {"DELETE", p + "/teaching/classes/" + id},
		{"GET", p + "/teaching/classes/" + id + "/examples"}, {"POST", p + "/teaching/classes/" + id + "/examples"},
		{"POST", p + "/teaching/examples/bulk"},
		{"PATCH", p + "/teaching/examples/" + id}, {"DELETE", p + "/teaching/examples/" + id},
		{"GET", p + "/teaching/assignments"}, {"PUT", p + "/teaching/assignments"},
		{"DELETE", p + "/teaching/assignments/" + id},
		{"GET", p + "/teaching/readiness"}, {"POST", p + "/teaching/retrain-request"},
		{"POST", p + "/assistant/chat"},
		{"POST", p + "/assistant/actions/" + id + "/confirm"},
		{"POST", p + "/assistant/actions/" + id + "/reject"},
		{"POST", p + "/agent/query"},
	}
}

var topRoutes = []routeCase{
	{"GET", "/metrics"}, {"GET", "/api/v1/admin/accounts"}, {"POST", "/api/v1/admin/accounts"},
	{"POST", "/api/v1/auth/logout"}, {"GET", "/api/v1/sites"}, {"POST", "/api/v1/sites"},
	{"GET", "/api/v1/cameras"}, {"GET", "/api/v1/zones"}, {"GET", "/api/v1/dashboard/metrics"},
	{"GET", "/api/v1/production/summary"},
	{"GET", "/api/v1/learning/review-queue"}, {"POST", "/api/v1/learning/review-queue/x/decision"},
	{"GET", "/api/v1/learning/review-queue/x/snapshot"}, {"GET", "/api/v1/learning/model-status"},
	{"GET", "/api/v1/learning/retrain-jobs"}, {"POST", "/api/v1/learning/models/promote"},
	{"POST", "/api/v1/learning/models/rollback"},
	{"GET", "/api/v1/analytics/dashboard"}, {"GET", "/api/v1/reports/export"},
	{"GET", "/api/v1/persons/x"}, {"GET", "/api/v1/violations"}, {"GET", "/api/v1/violations/x/snapshot"},
	{"GET", "/api/v1/violations/x/clip"}, {"POST", "/api/v1/violations/x/media-ticket"},
	{"GET", "/api/v1/events"}, {"GET", "/api/v1/alerts/inbox"},
	{"POST", "/api/v1/alerts/actions"}, {"POST", "/api/v1/webrtc/sdp"}, {"POST", "/api/v1/ws-ticket"},
}

func routeLogin(t *testing.T, s *Server, user, pw string) string {
	b, _ := json.Marshal(map[string]string{"username": user, "password": pw})
	w := httptest.NewRecorder()
	s.handleLogin(w, httptest.NewRequest("POST", "/", strings.NewReader(string(b))))
	if w.Code != 200 {
		t.Fatalf("login %s: %d", user, w.Code)
	}
	var out map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &out)
	return out["token"].(string)
}

func serve(h http.Handler, c routeCase, token string) int {
	r := httptest.NewRequest(c.method, c.path, strings.NewReader("{}"))
	r.Header.Set("Content-Type", "application/json")
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w.Code
}

// Every sensitive route must refuse a caller without a valid token (401), an operator of another
// site (403 on every site route), and an operator on admin-only routes (403).
func TestEveryRouteEnforcesAuthenticationRoleAndSite(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ctx := context.Background()
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-route-matrix-signing-key-long-enough")
	mux := http.NewServeMux()
	s.RegisterRoutes(mux)

	site := uuid.NewString()
	other := uuid.NewString()
	user := "matrix-" + uuid.NewString()[:8]
	pw := uuid.NewString() + uuid.NewString()
	if e := accounts.Create(ctx, postgres.NewDBFromPool(db), user, pw); e != nil {
		t.Fatal(e)
	}
	defer db.Exec(`DELETE FROM operators WHERE username=$1`, user)
	if _, e := db.Exec(`UPDATE operators SET allowed_sites=$1 WHERE username=$2`, pq.Array([]string{other}), user); e != nil {
		t.Fatal(e)
	}
	resetLoginLimiter()
	token := routeLogin(t, s, user, pw)

	all := append(append([]routeCase{}, topRoutes...), siteRoutes(site)...)
	t.Logf("checking %d routes", len(all))
	if code := serve(mux, routeCase{"GET", "/healthz"}, ""); code != http.StatusOK {
		t.Fatalf("control: healthz must be public, got %d", code)
	}
	for _, c := range all {
		if code := serve(mux, c, ""); code != http.StatusUnauthorized {
			t.Errorf("no token: %s %s returned %d, want 401", c.method, c.path, code)
		}
		if code := serve(mux, c, "not-a-jwt"); code != http.StatusUnauthorized {
			t.Errorf("bad token: %s %s returned %d, want 401", c.method, c.path, code)
		}
	}
	for _, c := range siteRoutes(site) {
		if code := serve(mux, c, token); code != http.StatusForbidden {
			t.Errorf("wrong-site operator: %s %s returned %d, want 403", c.method, c.path, code)
		}
	}
	// Operator role on routes that only the IT admin may use.
	adminOnly := []routeCase{
		{"GET", "/api/v1/admin/accounts"}, {"POST", "/api/v1/admin/accounts"}, {"POST", "/api/v1/sites"},
	}
	for _, c := range adminOnly {
		if code := serve(mux, c, token); code != http.StatusForbidden {
			t.Errorf("operator on admin route: %s %s returned %d, want 403", c.method, c.path, code)
		}
	}
	// Biometric photo routes are admin only even for an operator of the right site.
	if _, e := db.Exec(`UPDATE operators SET allowed_sites=$1 WHERE username=$2`, pq.Array([]string{site}), user); e != nil {
		t.Fatal(e)
	}
	resetLoginLimiter()
	own := routeLogin(t, s, user, pw)
	for _, c := range []routeCase{
		{"POST", "/api/v1/sites/" + site + "/employees/emp1/photos"},
		{"GET", "/api/v1/sites/" + site + "/employees/emp1/photos/" + uuid.NewString()},
		{"DELETE", "/api/v1/sites/" + site + "/employees/emp1/photos/" + uuid.NewString()},
		{"PUT", "/api/v1/sites/" + site + "/identity-settings"},
		{"PUT", "/api/v1/sites/" + site + "/shifts"},
		{"PUT", "/api/v1/sites/" + site + "/cameras/cam1/gate-line"},
		{"DELETE", "/api/v1/sites/" + site + "/cameras/cam1/gate-line"},
		{"PUT", "/api/v1/sites/" + site + "/cameras/cam1/calibration"},
		{"DELETE", "/api/v1/sites/" + site + "/cameras/cam1/calibration"},
		{"POST", "/api/v1/sites/" + site + "/zones-v2"},
		{"PUT", "/api/v1/sites/" + site + "/zones-v2/z1"},
		{"DELETE", "/api/v1/sites/" + site + "/zones-v2/z1"},
		{"POST", "/api/v1/sites/" + site + "/doors"},
		{"PUT", "/api/v1/sites/" + site + "/doors/d1"},
		{"DELETE", "/api/v1/sites/" + site + "/doors/d1"},
		{"PUT", "/api/v1/sites/" + site + "/cameras/cam1/keep-clear"},
		{"DELETE", "/api/v1/sites/" + site + "/cameras/cam1/keep-clear"},
		{"PUT", "/api/v1/sites/" + site + "/safety/rules/fall"},
		{"PUT", "/api/v1/sites/" + site + "/retention"},
		{"GET", "/api/v1/sites/" + site + "/feedback/export"},
		{"POST", "/api/v1/sites/" + site + "/violations/clean"},
		{"DELETE", "/api/v1/sites/" + site + "/violations/" + uuid.NewString()},
		// Person enrollment photos and enroll-from-violation create
		// biometric material: admin only, like employee photos.
		{"POST", "/api/v1/sites/" + site + "/person-registry/enroll-from-violation"},
		{"POST", "/api/v1/sites/" + site + "/person-registry/" + uuid.NewString() + "/photo"},
		{"GET", "/api/v1/sites/" + site + "/person-registry/" + uuid.NewString() + "/photo"},
		// Removing an enrollment destroys biometric material with it:
		// admin only as well.
		{"DELETE", "/api/v1/sites/" + site + "/person-registry/" + uuid.NewString()},
		// Teaching definitions, assignments and retrain requests are admin only.
		{"POST", "/api/v1/sites/" + site + "/teaching/classes"},
		{"PATCH", "/api/v1/sites/" + site + "/teaching/classes/" + uuid.NewString()},
		{"DELETE", "/api/v1/sites/" + site + "/teaching/classes/" + uuid.NewString()},
		{"PUT", "/api/v1/sites/" + site + "/teaching/assignments"},
		{"DELETE", "/api/v1/sites/" + site + "/teaching/assignments/" + uuid.NewString()},
		{"POST", "/api/v1/sites/" + site + "/teaching/retrain-request"},
	} {
		if code := serve(mux, c, own); code != http.StatusForbidden {
			t.Errorf("site operator on admin-only route: %s %s returned %d, want 403", c.method, c.path, code)
		}
	}
}
