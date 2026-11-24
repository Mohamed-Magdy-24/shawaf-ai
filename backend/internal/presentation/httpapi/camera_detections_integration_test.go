package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestCameraDetectionsProxyIsHonest(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'det-test','test','UTC')`, site, "D"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	other := uuid.NewString()
	workerSite := site
	var running = true
	var withOverlay = true
	worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer tok" || r.URL.Path != "/detections" || r.URL.Query().Get("camera_id") != "c1" {
			w.WriteHeader(401)
			return
		}
		body := map[string]interface{}{"site_id": workerSite, "running": running, "overlay": nil}
		if running && withOverlay {
			body["overlay"] = map[string]interface{}{"age_ms": 120, "frame_width": 704, "frame_height": 576,
				"polygon":    [][]float64{{0, 0}, {1, 0}, {1, 1}, {0, 1}},
				"detections": []map[string]interface{}{{"x1": 0.1, "y1": 0.2, "x2": 0.3, "y2": 0.9, "track_id": 4, "label": "person", "confidence": 0.8, "in_zone": true}}}
		}
		json.NewEncoder(w).Encode(body)
	}))
	defer worker.Close()
	t.Setenv("WORKER_CONTROL_URL", worker.URL)
	t.Setenv("WORKER_CONTROL_TOKEN", "tok")
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,'c1','cam','x')`, site); err != nil {
		t.Fatalf("cannot insert camera: %v", err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	get := func(cam string) (int, map[string]interface{}) {
		r := httptest.NewRequest("GET", "/", nil)
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: "viewer", SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		s.handleCameraDetections(w, r, site, cam)
		var out map[string]interface{}
		json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	if code, _ := get("nope"); code != 404 {
		t.Fatalf("unknown camera must 404, got %d", code)
	}
	code, out := get("c1")
	ov, _ := out["overlay"].(map[string]interface{})
	if code != 200 || ov == nil || len(ov["detections"].([]interface{})) != 1 {
		t.Fatalf("real detections not passed through: %d %v", code, out)
	}
	if _, leaked := out["site_id"]; leaked {
		t.Fatal("worker site id must not be forwarded")
	}
	withOverlay = false
	if _, out = get("c1"); out["overlay"] != nil || out["reason"] != "no_frame_inferred_yet" {
		t.Fatalf("no frame yet must say so: %v", out)
	}
	running = false
	if _, out = get("c1"); out["overlay"] != nil || out["reason"] != "inference_not_running" {
		t.Fatalf("stopped inference must say so: %v", out)
	}
	running, withOverlay, workerSite = true, true, other
	if _, out = get("c1"); out["overlay"] != nil || out["reason"] != "worker_other_site" {
		t.Fatalf("other-site worker must not leak detections: %v", out)
	}
	worker.Close()
	if _, out = get("c1"); out["overlay"] != nil || out["reason"] != "worker_unreachable" {
		t.Fatalf("unreachable worker must say so: %v", out)
	}
}
