package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const idTestSite = "11111111-1111-1111-1111-111111111111"

func adminReq(method, path string, payload map[string]interface{}) *http.Request {
	body, _ := json.Marshal(payload)
	req := httptest.NewRequest(method, path, bytes.NewReader(body))
	claims := &UserClaims{UserID: "adm-1", Role: "admin"}
	return req.WithContext(context.WithValue(req.Context(), "user_claims", claims))
}

func TestGeneratedCameraIDsAreUniqueAndURLSafe(t *testing.T) {
	a, b := generatedCameraID("Main Gate / East"), generatedCameraID("Main Gate / East")
	if a == b {
		t.Fatalf("same name produced the same id %q", a)
	}
	for _, id := range []string{a, b, generatedCameraID("!!!"), generatedCameraID(strings.Repeat("x", 300))} {
		if !validResourceID(id) {
			t.Fatalf("generated id %q is not valid", id)
		}
	}
}

func TestRegisterCameraRejectsUnsafeIDAndDuplicateNameKeepsBoth(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	repo := &mockCameraRepo{}
	server.SetPorts(repo, nil, nil, nil)

	rec := httptest.NewRecorder()
	server.handleRegisterSiteCamera(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
		"camera_id": "../etc/passwd", "name": "Bad", "rtsp_sub_url": "rtsp://192.168.1.50/sub"}), idTestSite)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("unsafe id must be rejected, got %d", rec.Code)
	}

	for i := 0; i < 2; i++ {
		rec = httptest.NewRecorder()
		server.handleRegisterSiteCamera(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
			"name": "Dock", "rtsp_sub_url": "rtsp://192.168.1.50/sub"}), idTestSite)
		if rec.Code != http.StatusCreated {
			t.Fatalf("register %d: %d %s", i, rec.Code, rec.Body.String())
		}
	}
	if len(repo.registered) != 2 || repo.registered[0].CameraID == repo.registered[1].CameraID {
		t.Fatalf("two cameras with one name must keep distinct ids: %+v", repo.registered)
	}
}

func TestRegisterNVRRejectsNonPermittedHost(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	server.SetPorts(&mockCameraRepo{}, nil, nil, nil)
	for _, host := range []string{"127.0.0.1", "169.254.169.254", "evil.example.com", "10.0.0.1@evil"} {
		rec := httptest.NewRecorder()
		server.handleSiteNVRs(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
			"name": "N", "vendor": "DAHUA", "host_ip": host, "username": "u", "password": "p"}), idTestSite)
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("host %q: expected 400, got %d", host, rec.Code)
		}
	}
	// A normal factory LAN address must pass validation (no encryption key configured here,
	// so the request stops later with 503, which proves the host check did not reject it).
	rec := httptest.NewRecorder()
	server.handleSiteNVRs(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
		"name": "N", "vendor": "DAHUA", "host_ip": "10.10.10.50", "username": "u", "password": "p"}), idTestSite)
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("LAN host should pass validation, got %d %s", rec.Code, rec.Body.String())
	}
}
