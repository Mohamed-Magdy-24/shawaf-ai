package httpapi

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Operators must never receive camera credentials through the active-streams list.
func TestActiveStreamsNeverReturnsCameraCredentials(t *testing.T) {
	const site = "11111111-1111-1111-1111-111111111111"
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	repo := &mockCameraRepo{registered: []*ports.Camera{{
		SiteID: site, CameraID: "c1", Name: "Cam", Status: "ACTIVE",
		RTSPURL: "rtsp://admin:SuperSecretPw@10.1.2.3:554/cam/realmonitor?channel=1&subtype=1",
	}}}
	server.SetPorts(repo, nil, nil, nil)

	req := httptest.NewRequest(http.MethodGet, "/api/v1/sites/"+site+"/active-streams", nil)
	rec := httptest.NewRecorder()
	server.handleSiteActiveStreams(rec, req, site)

	if rec.Code != http.StatusOK {
		t.Fatalf("status %d", rec.Code)
	}
	body := rec.Body.String()
	if strings.Contains(body, "SuperSecretPw") || strings.Contains(body, "admin:") {
		t.Fatalf("credentials leaked in response: %s", body)
	}
	if !strings.Contains(body, "10.1.2.3") {
		t.Fatalf("expected sanitized host in response: %s", body)
	}
}
