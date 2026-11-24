package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type mockNVRRepo struct{ saved []*ports.NVR }

func (m *mockNVRRepo) RegisterNVR(_ context.Context, n *ports.NVR) error {
	m.saved = append(m.saved, n)
	return nil
}
func (m *mockNVRRepo) GetNVRs(context.Context, string) ([]*ports.NVR, error) { return m.saved, nil }
func (m *mockNVRRepo) GetNVR(context.Context, string, string) (*ports.NVR, error) {
	return nil, ports.ErrCameraNotFound
}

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
			"name": "Dock", "fps_target": 10, "rtsp_sub_url": "rtsp://192.168.1.50/sub"}), idTestSite)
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
	nvrs := &mockNVRRepo{}
	server.nvrPort = nvrs
	server.encryptionKey = "test_encryption_key_32_bytes_long_0001"
	for _, host := range []string{"169.254.169.254", "0.0.0.0", "evil.example.com", "10.0.0.1@evil"} {
		rec := httptest.NewRecorder()
		server.handleSiteNVRs(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
			"name": "N", "vendor": "DAHUA", "host_ip": host, "username": "u", "password": "p"}), idTestSite)
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("host %q: expected 400, got %d", host, rec.Code)
		}
	}
	// A normal factory LAN address must pass the host check and be stored.
	rec := httptest.NewRecorder()
	server.handleSiteNVRs(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
		"name": "N", "vendor": "DAHUA", "host_ip": "10.10.10.50", "username": "u", "password": "p"}), idTestSite)
	if rec.Code != http.StatusCreated || len(nvrs.saved) != 1 {
		t.Fatalf("LAN host should be accepted, got %d %s", rec.Code, rec.Body.String())
	}
	if len(nvrs.saved) == 1 && strings.Contains(nvrs.saved[0].EncryptedPassword, "\"p\"") {
		t.Fatal("password must be stored encrypted")
	}
}

type employeeSpy struct{ saved int }

func (e *employeeSpy) RegisterEmployee(context.Context, *ports.Employee, []byte, string) error {
	e.saved++
	return nil
}
func (e *employeeSpy) GetEmployees(context.Context, string) ([]*ports.Employee, error) {
	return nil, nil
}
func (e *employeeSpy) GetEmployee(context.Context, string, string) (*ports.Employee, error) {
	return nil, ports.ErrCameraNotFound
}
func (e *employeeSpy) GetEmployeePresence(context.Context, string) ([]*ports.EmployeePresenceRecord, error) {
	return nil, nil
}
func (e *employeeSpy) GetEmployeeEmbeddings(context.Context, string) ([]*ports.EmployeeEmbeddingRecord, error) {
	return nil, nil
}

func TestEmployeePhotoMustBeAnImage(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	spy := &employeeSpy{}
	server.employeePort = spy
	rec := httptest.NewRecorder()
	server.handleSiteEmployees(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
		"employee_id": "emp1", "full_name": "A B", "photo_base64": "PD9waHAgZWNobyAxOyA/Pg=="}), idTestSite)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("non-image upload must be rejected, got %d %s", rec.Code, rec.Body.String())
	}
	if spy.saved != 0 {
		t.Fatal("rejected photo must not create an employee")
	}
}

func TestEmbeddingsExportIsNotImplemented(t *testing.T) {
	s := &Server{}
	rec := httptest.NewRecorder()
	s.handleSiteEmbeddings(rec, httptest.NewRequest(http.MethodGet, "/x", nil), "site")
	if rec.Code != http.StatusNotImplemented {
		t.Fatalf("want 501, got %d", rec.Code)
	}
}
