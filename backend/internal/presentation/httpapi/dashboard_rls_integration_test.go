package httpapi

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

// Regression: dashboard counters, the zone list and the events export read row-level-security
// tables. Through a plain pool connection they silently returned zero rows.
func TestDashboardZonesAndExportSeeRealRowsUnderRLS(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'dash-test','test','UTC')`, site, "H"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	tx, _ := db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	for _, q := range []string{
		`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,'c1','cam','x')`,
		`INSERT INTO camera_health(site_id, camera_id, online, fps_decoded, dropped_frames, last_heartbeat_at) VALUES($1,'c1',true,5,0,NOW())`,
		`INSERT INTO zones(site_id, zone_id, camera_id, name, polygon_geojson, risk_type) VALUES($1,'z1','c1','Z','{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]]]}','RESTRICTED_AREA')`,
	} {
		if _, err := tx.Exec(q, site); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	if _, err := tx.Exec(`INSERT INTO events(event_id, site_id, camera_id, zone_id, event_type, severity, occurred_at, received_at, state, model_id, model_version, rule_id, rule_version, confidence, snapshot_rel_path)
		VALUES($1,$2,'c1','z1','restricted_zone.entry.detected','CRITICAL',NOW(),NOW(),'NEW','m','1','r','1',0.9,'p.jpg')`, uuid.NewString(), site); err != nil {
		t.Fatalf("event insert: %v", err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	claims := &UserClaims{Role: "admin", SiteIDs: []string{site}}
	r := httptest.NewRequest("GET", "/", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", claims))
	w := httptest.NewRecorder()
	s.handleSiteDashboardMetrics(w, r, site)
	var out struct {
		Metrics map[string]float64 `json:"metrics"`
	}
	json.Unmarshal(w.Body.Bytes(), &out)
	if out.Metrics["total_cameras"] != 1 || out.Metrics["online_cameras"] != 1 || out.Metrics["events_24h"] != 1 || out.Metrics["active_alerts"] != 1 {
		t.Fatalf("dashboard shows zeros for real rows: %s", w.Body.String())
	}
	zr := httptest.NewRequest("GET", "/api/v1/zones?site_id="+site, nil)
	zr = zr.WithContext(context.WithValue(zr.Context(), "user_claims", claims))
	zw := httptest.NewRecorder()
	s.handleZones(zw, zr)
	var zones struct {
		Zones []map[string]interface{} `json:"zones"`
	}
	json.Unmarshal(zw.Body.Bytes(), &zones)
	if len(zones.Zones) != 1 {
		t.Fatalf("zones list empty for a real zone: %d %s", zw.Code, zw.Body.String())
	}
	ew := httptest.NewRecorder()
	s.handleExportEvents(ew, r, site)
	if ew.Body.Len() == 0 || len(ew.Body.String()) < 200 {
		t.Fatalf("events export has no data row: %q", ew.Body.String())
	}
}
