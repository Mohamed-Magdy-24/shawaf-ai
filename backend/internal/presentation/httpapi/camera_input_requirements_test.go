package httpapi

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestRegisterCameraRequiresFPSAndStreamPath(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	post := func(m map[string]interface{}) int {
		rec := httptest.NewRecorder()
		s.handleRegisterSiteCamera(rec, adminReq(http.MethodPost, "/x", m), idTestSite)
		return rec.Code
	}
	base := func() map[string]interface{} {
		return map[string]interface{}{"name": "Req test", "rtsp_url": "rtsp://192.168.1.50:554/live/ch1", "fps_target": 10}
	}
	if c := post(base()); c != http.StatusCreated {
		t.Fatalf("valid camera: %d", c)
	}
	for name, mutate := range map[string]func(m map[string]interface{}){
		"no fps":      func(m map[string]interface{}) { delete(m, "fps_target") },
		"zero fps":    func(m map[string]interface{}) { m["fps_target"] = 0 },
		"fps too big": func(m map[string]interface{}) { m["fps_target"] = 61 },
		"negative":    func(m map[string]interface{}) { m["fps_target"] = -3 },
		"no path":     func(m map[string]interface{}) { m["rtsp_url"] = "rtsp://192.168.1.50:554" },
		"slash only":  func(m map[string]interface{}) { m["rtsp_url"] = "rtsp://192.168.1.50:554/" },
		"bad port":    func(m map[string]interface{}) { m["rtsp_url"] = "rtsp://192.168.1.50:70000/live" },
	} {
		m := base()
		mutate(m)
		if c := post(m); c != http.StatusBadRequest {
			t.Errorf("%s: expected 400, got %d", name, c)
		}
	}
}

// A camera stored without a target (legacy NULL) is listed with fps_target null, never 15.
func TestLegacyCameraWithoutFPSIsListedAsNotSet(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ensureTestCamera(t, db, hardeningSite, "fx_cam_nofps") // inserted without fps_target
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	rec := httptest.NewRecorder()
	s.handleCameras(rec, withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/cameras?site_id="+hardeningSite, nil), []string{hardeningSite}, "operator"))
	if rec.Code != http.StatusOK {
		t.Fatalf("list: %d %s", rec.Code, rec.Body.String())
	}
	var body struct {
		Cameras []map[string]interface{} `json:"cameras"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &body)
	found := false
	for _, c := range body.Cameras {
		if c["id"] == "fx_cam_nofps" {
			found = true
			if c["fps_target"] != nil {
				t.Errorf("expected null fps_target, got %v", c["fps_target"])
			}
		}
	}
	if !found {
		t.Fatalf("camera not listed: %s", rec.Body.String())
	}
}

func TestProbeIsAdminOnlyAndValidatesPort(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	call := func(role string, payload map[string]interface{}) int {
		b, _ := json.Marshal(payload)
		rec := httptest.NewRecorder()
		r := httptest.NewRequest(http.MethodPost, "/x", bytes.NewReader(b))
		s.handleCameraTestConnection(rec, withClaims(r, []string{idTestSite}, role), idTestSite)
		return rec.Code
	}
	if c := call("operator", map[string]interface{}{"rtsp_url": "rtsp://192.168.1.50/live"}); c != http.StatusForbidden {
		t.Errorf("operator must not probe: %d", c)
	}
	probeLimiter = NewRateLimiter(1000, 1000)
	if c := call("admin", map[string]interface{}{"host_ip": "192.168.1.50", "port": 70000, "custom_path": "live"}); c != http.StatusBadRequest {
		t.Errorf("port out of range must be 400: %d", c)
	}
	if c := call("admin", map[string]interface{}{"rtsp_url": "rtsp://192.168.1.50:554"}); c != http.StatusBadRequest {
		t.Errorf("missing stream path must be 400: %d", c)
	}
}
