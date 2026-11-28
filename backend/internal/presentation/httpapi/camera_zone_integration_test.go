package httpapi

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestCameraZoneStoredPerCameraAndPushedToWorker(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	site := uuid.NewString()
	other := uuid.NewString()
	for _, id := range []string{site, other} {
		if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'zone-test','test','UTC')`, id, "Z"+id[:8]); err != nil {
			t.Skipf("cannot create a test site with this DB role: %v", err)
		}
		defer db.Exec(`DELETE FROM sites WHERE id=$1`, id)
	}
	var pushed []map[string]interface{}
	worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		var m map[string]interface{}
		json.Unmarshal(b, &m)
		pushed = append(pushed, m)
		json.NewEncoder(w).Encode(map[string]interface{}{"status": "zone_applied"})
	}))
	defer worker.Close()
	t.Setenv("WORKER_CONTROL_URL", worker.URL)
	t.Setenv("WORKER_CONTROL_TOKEN", "tok")
	for _, id := range []string{site, other} {
		tx, _ := db.Begin()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, id)
		if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,'c1','cam','x')`, id); err != nil {
			t.Fatal(err)
		}
		tx.Commit()
	}
	do := func(method, body, role, siteID string) (int, map[string]interface{}) {
		r := httptest.NewRequest(method, "/", strings.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: role, SiteIDs: []string{siteID}}))
		w := httptest.NewRecorder()
		s.handleCameraZone(w, r, siteID, "c1")
		var out map[string]interface{}
		json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	if _, out := do("GET", "", "viewer", site); out["has_zone"] != false {
		t.Fatalf("a camera starts with no zone: %v", out)
	}
	if code, _ := do("PUT", `{"polygon":[[0.1,0.1],[0.9,0.1],[0.9,0.9]]}`, "viewer", site); code != 403 {
		t.Fatalf("viewer must not draw zones: %d", code)
	}
	for _, bad := range []string{`{"polygon":[[0,0],[1,1]]}`, `{"polygon":[[0,0],[2,0],[1,1]]}`, `{"polygon":[[0,0],[0.5,0.5],[1,1]]}`, `{}`} {
		if code, _ := do("PUT", bad, "admin", site); code != 400 {
			t.Fatalf("bad zone %s accepted: %d", bad, code)
		}
	}
	code, out := do("PUT", `{"name":"Press area","rule_mode":"FORBIDDEN","polygon":[[0.1,0.1],[0.9,0.1],[0.9,0.9],[0.1,0.9]]}`, "operator", site)
	if code != 200 || out["worker"] != "applied_to_running_camera" {
		t.Fatalf("save failed: %d %v", code, out)
	}
	if len(pushed) != 1 || len(pushed[0]["polygon"].([]interface{})) != 4 || pushed[0]["camera_id"] != "c1" {
		t.Fatalf("zone not pushed to worker: %v", pushed)
	}
	if _, out = do("GET", "", "viewer", site); out["has_zone"] != true || len(out["polygon"].([]interface{})) != 4 {
		t.Fatalf("zone not stored: %v", out)
	}
	if _, out = do("GET", "", "viewer", other); out["has_zone"] != false {
		t.Fatalf("zone leaked across sites: %v", out)
	}
	req := httptest.NewRequest("GET", "/", nil)
	fields := s.workerZoneFields(req, site, "c1")
	if len(fields["polygon"].([]interface{})) != 4 || fields["zone_id"] == "" {
		t.Fatalf("start payload lacks the stored zone: %v", fields)
	}
	if code, out = do("DELETE", ``, "admin", site); code != 200 || out["has_zone"] != false {
		t.Fatalf("clear failed: %d %v", code, out)
	}
	if len(pushed) != 2 || len(pushed[1]["polygon"].([]interface{})) != 0 {
		t.Fatalf("clear not pushed to worker: %v", pushed)
	}
	if _, out = do("GET", "", "viewer", site); out["has_zone"] != false {
		t.Fatalf("zone still present after clear: %v", out)
	}
	if f := s.workerZoneFields(req, site, "c1"); len(f["polygon"].([]interface{})) != 0 {
		t.Fatalf("cleared zone still sent on start: %v", f)
	}
}
