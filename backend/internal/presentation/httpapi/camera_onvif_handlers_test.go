package httpapi

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/onvif"
)

var discoverCalls int

func discoverReq(t *testing.T, role, body string) *httptest.ResponseRecorder {
	t.Helper()
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	site := "11111111-1111-1111-1111-111111111111"
	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/"+site+"/cameras/onvif-discover", bytes.NewBufferString(body))
	discoverCalls++
	req.RemoteAddr = fmt.Sprintf("10.1.%d.%d:5000", discoverCalls/250, discoverCalls%250) // the limiter is per client address
	req = withClaims(req, []string{site}, role)
	rec := httptest.NewRecorder()
	server.handleCameraONVIFDiscover(rec, req, site)
	return rec
}

func TestONVIFDiscoverIsAdminOnlyAndChecksTheTarget(t *testing.T) {
	called := false
	old := discoverONVIF
	discoverONVIF = func(context.Context, string, int, string, string) (*onvif.Result, error) {
		called = true
		return &onvif.Result{Device: onvif.Device{Manufacturer: "HIKVISION"}, Streams: []onvif.Stream{{Profile: "p", RTSPPath: "/Streaming/Channels/101", RTSPPort: 554}}}, nil
	}
	defer func() { discoverONVIF = old }()

	if rec := discoverReq(t, "operator", `{"host_ip":"10.0.0.5"}`); rec.Code != 403 || called {
		t.Fatalf("operator: %d", rec.Code)
	}
	for _, body := range []string{`{"host_ip":"cam.example.com"}`, `{"host_ip":"169.254.169.254"}`, `{"host_ip":"10.0.0.5","port":22}`, `{"host_ip":"10.0.0.5","port":70000}`, `nope`} {
		if rec := discoverReq(t, "admin", body); rec.Code != 400 || called {
			t.Fatalf("%s: %d %s", body, rec.Code, rec.Body.String())
		}
	}
	rec := discoverReq(t, "admin", `{"host_ip":"10.0.0.5","username":"admin","password":"x"}`)
	if rec.Code != 200 || !called || !bytes.Contains(rec.Body.Bytes(), []byte(`"brand":"HIKVISION"`)) || !bytes.Contains(rec.Body.Bytes(), []byte("/Streaming/Channels/101")) {
		t.Fatalf("%d %s", rec.Code, rec.Body.String())
	}
}

func TestONVIFDiscoverMapsFailuresWithoutLeakingTheCamerasWords(t *testing.T) {
	old := discoverONVIF
	defer func() { discoverONVIF = old }()
	discoverONVIF = func(context.Context, string, int, string, string) (*onvif.Result, error) { return nil, onvif.ErrAuth }
	if rec := discoverReq(t, "admin", `{"host_ip":"10.0.0.5"}`); rec.Code != 422 {
		t.Fatalf("auth: %d", rec.Code)
	}
	discoverONVIF = func(context.Context, string, int, string, string) (*onvif.Result, error) {
		return nil, context.DeadlineExceeded
	}
	rec := discoverReq(t, "admin", `{"host_ip":"10.0.0.6"}`)
	if rec.Code != 502 || bytes.Contains(rec.Body.Bytes(), []byte("deadline")) {
		t.Fatalf("%d %s", rec.Code, rec.Body.String())
	}
}
