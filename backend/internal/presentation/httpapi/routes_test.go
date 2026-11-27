package httpapi

import (
	"bytes"
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

func TestHandleHealthz(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	req := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	rec := httptest.NewRecorder()

	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200, got %d", rec.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}

	if resp["status"] != "SERVING" {
		t.Fatalf("expected status SERVING, got %v", resp["status"])
	}
}

func TestHandleAlertAction_FR_ALT_008_Violation(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// Payload with DISMISS and empty note
	payload := map[string]string{
		"site_id":  "11111111-1111-1111-1111-111111111111",
		"event_id": "evt-001",
		"action":   "DISMISS",
		"note":     "   ", // empty / whitespace only
	}
	body, _ := json.Marshal(payload)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/alerts/actions", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")

	// Attach user claims to context
	claims := &UserClaims{
		UserID:   "user-01",
		FullName: "sec_mgr",
		Role:     "operator",
		SiteIDs:  []string{"11111111-1111-1111-1111-111111111111"},
	}
	ctx := context.WithValue(req.Context(), "user_claims", claims)
	req = req.WithContext(ctx)

	rec := httptest.NewRecorder()
	server.handleAlertAction(rec, req)

	// Expect HTTP 400 Bad Request
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected HTTP 400 on FR-ALT-008 violation, got %d. Body: %s", rec.Code, rec.Body.String())
	}

	if !bytes.Contains(rec.Body.Bytes(), []byte("FR-ALT-008 violation")) {
		t.Fatalf("expected response to mention 'FR-ALT-008 violation', got: %s", rec.Body.String())
	}
}

func TestHandleWebRTCSDP_D011_OperatorDenied(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	payload := map[string]string{
		"site_id":   "11111111-1111-1111-1111-111111111111",
		"camera_id": "bnf_cam_01",
		"sdp":       "v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\n",
	}
	body, _ := json.Marshal(payload)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/webrtc/sdp", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")

	// Claims for factory_operator (Forbidden per D-011)
	claims := &UserClaims{
		UserID:   "op-01",
		FullName: "operator_bnf",
		Role:     "factory_operator",
		SiteIDs:  []string{"11111111-1111-1111-1111-111111111111"},
	}
	ctx := context.WithValue(req.Context(), "user_claims", claims)
	req = req.WithContext(ctx)

	rec := httptest.NewRecorder()
	server.handleWebRTCSDP(rec, req)

	// Expect HTTP 403 Forbidden
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected HTTP 403 Forbidden per D-011, got %d. Body: %s", rec.Code, rec.Body.String())
	}

	if !bytes.Contains(rec.Body.Bytes(), []byte("D-011 role policy denies live video access")) {
		t.Fatalf("expected D-011 rejection message, got: %s", rec.Body.String())
	}
}

func TestAuthMiddleware_Unauthorized(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	// Request without Authorization header
	req := httptest.NewRequest(http.MethodGet, "/api/v1/sites", nil)
	rec := httptest.NewRecorder()

	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected HTTP 401 Unauthorized for missing token, got %d", rec.Code)
	}
}

func TestJWT_SigningAndValidation(t *testing.T) {
	secret := []byte("test_jwt_secret_32bytes_min_1234")

	claims := &UserClaims{
		UserID:   "user-test-123",
		FullName: "sec_mgr_bnf",
		Role:     "operator",
		SiteIDs:  []string{"11111111-1111-1111-1111-111111111111"},
		RegisteredClaims: jwt.RegisteredClaims{
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(1 * time.Hour)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			Subject:   "user-test-123",
		},
	}

	token := jwt.NewWithClaims(jwt.SigningMethodHS256, claims)
	tokenStr, err := token.SignedString(secret)
	if err != nil {
		t.Fatalf("failed to sign token: %v", err)
	}

	// Verify token
	parsedClaims := &UserClaims{}
	parsedToken, err := jwt.ParseWithClaims(tokenStr, parsedClaims, func(t *jwt.Token) (interface{}, error) {
		return secret, nil
	})
	if err != nil || !parsedToken.Valid {
		t.Fatalf("token validation failed: %v", err)
	}

	if parsedClaims.Role != "operator" {
		t.Fatalf("expected role security_manager, got %s", parsedClaims.Role)
	}
}

type mockCameraRepo struct {
	registered []*ports.Camera
}

func (m *mockCameraRepo) RegisterCamera(ctx context.Context, cam *ports.Camera) error {
	m.registered = append(m.registered, cam)
	return nil
}

func (m *mockCameraRepo) GetCameras(ctx context.Context, siteID string) ([]*ports.Camera, error) {
	var res []*ports.Camera
	for _, c := range m.registered {
		if c.SiteID == siteID {
			res = append(res, c)
		}
	}
	return res, nil
}

func (m *mockCameraRepo) GetCamera(ctx context.Context, siteID, cameraID string) (*ports.Camera, error) {
	for _, c := range m.registered {
		if c.SiteID == siteID && c.CameraID == cameraID {
			return c, nil
		}
	}
	return nil, ports.ErrCameraNotFound
}

func TestHandleRegisterSiteCamera_RBAC_Denied(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mockRepo := &mockCameraRepo{}
	server.SetPorts(mockRepo, nil, nil, nil)

	payload := map[string]interface{}{
		"camera_id":    "test_cam_01",
		"name":         "Test Cam",
		"rtsp_sub_url": "rtsp://192.168.1.50/sub",
	}
	body, _ := json.Marshal(payload)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras", bytes.NewReader(body))
	claims := &UserClaims{
		UserID:  "op-1",
		Role:    "factory_operator",
		SiteIDs: []string{"11111111-1111-1111-1111-111111111111"},
	}
	req = req.WithContext(context.WithValue(req.Context(), "user_claims", claims))

	rec := httptest.NewRecorder()
	server.handleRegisterSiteCamera(rec, req, "11111111-1111-1111-1111-111111111111")

	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected HTTP 403 Forbidden for operator, got %d", rec.Code)
	}
}

func TestHandleRegisterSiteCamera_InvalidRTSP(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mockRepo := &mockCameraRepo{}
	server.SetPorts(mockRepo, nil, nil, nil)

	payload := map[string]interface{}{
		"camera_id":    "test_cam_01",
		"name":         "Test Cam",
		"rtsp_sub_url": "http://invalid-stream/video.mp4",
	}
	body, _ := json.Marshal(payload)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras", bytes.NewReader(body))
	claims := &UserClaims{
		UserID:  "mgr-1",
		Role:    "operator",
		SiteIDs: []string{"11111111-1111-1111-1111-111111111111"},
	}
	req = req.WithContext(context.WithValue(req.Context(), "user_claims", claims))

	rec := httptest.NewRecorder()
	server.handleRegisterSiteCamera(rec, req, "11111111-1111-1111-1111-111111111111")

	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected HTTP 400 Bad Request on invalid RTSP URL, got %d", rec.Code)
	}
}

func TestHandleRegisterSiteCamera_Success_Sanitized(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mockRepo := &mockCameraRepo{}
	server.SetPorts(mockRepo, nil, nil, nil)

	payload := map[string]interface{}{
		"camera_id":    "bnf_cam_new",
		"name":         "BNF Perimeter Gate 3",
		"rtsp_sub_url": "rtsp://admin:secret123@10.0.1.20:554/live/sub",
		"fps_target":   15,
	}
	body, _ := json.Marshal(payload)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras", bytes.NewReader(body))
	claims := &UserClaims{
		UserID:  "mgr-1",
		Role:    "operator",
		SiteIDs: []string{"11111111-1111-1111-1111-111111111111"},
	}
	req = req.WithContext(context.WithValue(req.Context(), "user_claims", claims))

	rec := httptest.NewRecorder()
	server.handleRegisterSiteCamera(rec, req, "11111111-1111-1111-1111-111111111111")

	if rec.Code != http.StatusCreated {
		t.Fatalf("expected HTTP 201 Created, got %d. Body: %s", rec.Code, rec.Body.String())
	}

	var resp struct {
		OK     bool         `json:"ok"`
		Camera ports.Camera `json:"camera"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}

	// Verify RTSP URL is sanitized and credentials are scrubbed
	if strings.Contains(resp.Camera.RTSPURL, "secret123") {
		t.Fatalf("SECURITY VIOLATION: credentials leaked in camera response: %s", resp.Camera.RTSPURL)
	}
	if resp.Camera.RTSPURL != "" {
		t.Fatal("camera create must omit the entire connection URL")
	}
}

func TestHandleSiteEmployees_503_BlockedByGovernance(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	req := httptest.NewRequest(http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/employees", nil)
	rec := httptest.NewRecorder()
	server.handleSiteEmployees(rec, req, "11111111-1111-1111-1111-111111111111")

	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected HTTP 503 Service Unavailable, got %d", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), "FEATURE_BLOCKED_BY_GOVERNANCE") {
		t.Fatalf("expected response to declare FEATURE_BLOCKED_BY_GOVERNANCE, got: %s", rec.Body.String())
	}
}

type fullMockRepo struct {
	mockCameraRepo
	nvrs       []*ports.NVR
	employees  []*ports.Employee
	presence   []*ports.EmployeePresenceRecord
	embeddings []*ports.EmployeeEmbeddingRecord
}

func (f *fullMockRepo) RegisterNVR(ctx context.Context, nvr *ports.NVR) error {
	f.nvrs = append(f.nvrs, nvr)
	return nil
}

func (f *fullMockRepo) GetNVRs(ctx context.Context, siteID string) ([]*ports.NVR, error) {
	return f.nvrs, nil
}

func (f *fullMockRepo) GetNVR(ctx context.Context, siteID, nvrID string) (*ports.NVR, error) {
	for _, n := range f.nvrs {
		if n.NVRID == nvrID {
			return n, nil
		}
	}
	return nil, ports.ErrNVRNotFound
}

func (f *fullMockRepo) RegisterEmployee(ctx context.Context, emp *ports.Employee, embeddingBytes []byte, photoSHA string) error {
	f.employees = append(f.employees, emp)
	if len(embeddingBytes) > 0 {
		f.embeddings = append(f.embeddings, &ports.EmployeeEmbeddingRecord{
			SiteID:             emp.SiteID,
			EmployeeID:         emp.EmployeeID,
			FullName:           emp.FullName,
			ModelVersion:       "mobilefacenet-v1",
			EmbeddingFp32Bytes: embeddingBytes,
			PhotoSHA256:        photoSHA,
		})
	}
	return nil
}

func (f *fullMockRepo) GetEmployees(ctx context.Context, siteID string) ([]*ports.Employee, error) {
	return f.employees, nil
}

func (f *fullMockRepo) GetEmployee(ctx context.Context, siteID, employeeID string) (*ports.Employee, error) {
	for _, e := range f.employees {
		if e.EmployeeID == employeeID {
			return e, nil
		}
	}
	return nil, ports.ErrEmployeeNotFound
}

func (f *fullMockRepo) GetEmployeePresence(ctx context.Context, siteID string) ([]*ports.EmployeePresenceRecord, error) {
	return f.presence, nil
}

func (f *fullMockRepo) GetEmployeeEmbeddings(ctx context.Context, siteID string) ([]*ports.EmployeeEmbeddingRecord, error) {
	return f.embeddings, nil
}

func TestHandleSiteNVRs_RegisterAndList(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	server.SetEncryptionKey("test-only-random-shaped-encryption-key")
	mock := &fullMockRepo{}
	server.SetPorts(mock, nil, nil, nil)

	payload := map[string]interface{}{
		"nvr_id":   "nvr_bnf_01",
		"name":     "BNF Main Gate NVR",
		"vendor":   "HIKVISION",
		"host_ip":  "10.0.1.10",
		"port":     554,
		"username": "admin",
		"password": "supersecretpassword",
	}
	body, _ := json.Marshal(payload)

	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/nvrs", bytes.NewReader(body))
	rec := httptest.NewRecorder()
	req = withClaims(req, []string{"11111111-1111-1111-1111-111111111111"}, "operator")
	server.handleSiteNVRs(rec, req, "11111111-1111-1111-1111-111111111111")

	if rec.Code != http.StatusCreated {
		t.Fatalf("expected HTTP 201 Created, got %d: %s", rec.Code, rec.Body.String())
	}

	// Verify GET list
	reqGet := httptest.NewRequest(http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/nvrs", nil)
	recGet := httptest.NewRecorder()
	server.handleSiteNVRs(recGet, reqGet, "11111111-1111-1111-1111-111111111111")

	if recGet.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 OK, got %d", recGet.Code)
	}

	var resp struct {
		NVRs []*ports.NVR `json:"nvrs"`
	}
	_ = json.Unmarshal(recGet.Body.Bytes(), &resp)
	if len(resp.NVRs) != 1 || resp.NVRs[0].NVRID != "nvr_bnf_01" {
		t.Fatalf("expected 1 NVR with ID nvr_bnf_01, got %v", resp.NVRs)
	}
}

func TestHandleSiteEmployees_RegisterAndPresence(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mock := &fullMockRepo{
		presence: []*ports.EmployeePresenceRecord{
			{
				SiteID:     "11111111-1111-1111-1111-111111111111",
				EmployeeID: "EMP-001",
				FullName:   "Ahmed Mansour",
				Department: "OPERATIONS",
				CameraID:   "bnf_cam_01",
				ZoneID:     "gate_north",
				Confidence: 0.94,
				LastSeenAt: time.Now().UTC(),
			},
		},
	}
	server.SetPorts(mock, nil, nil, nil)

	// Register employee
	empPayload := map[string]interface{}{
		"employee_id": "EMP-001",
		"full_name":   "Ahmed Mansour",
		"department":  "OPERATIONS",
	}
	body, _ := json.Marshal(empPayload)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/employees", bytes.NewReader(body))
	rec := httptest.NewRecorder()
	server.handleSiteEmployees(rec, req, "11111111-1111-1111-1111-111111111111")

	if rec.Code != http.StatusCreated {
		t.Fatalf("expected HTTP 201 Created, got %d: %s", rec.Code, rec.Body.String())
	}

	// Verify Presence GET
	reqPres := httptest.NewRequest(http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/presence", nil)
	recPres := httptest.NewRecorder()
	server.handleSitePresence(recPres, reqPres, "11111111-1111-1111-1111-111111111111")

	if recPres.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 OK, got %d", recPres.Code)
	}

	var presResp struct {
		TotalPresent int                             `json:"total_present"`
		Presence     []*ports.EmployeePresenceRecord `json:"presence"`
	}
	_ = json.Unmarshal(recPres.Body.Bytes(), &presResp)
	if presResp.TotalPresent != 1 || presResp.Presence[0].EmployeeID != "EMP-001" {
		t.Fatalf("expected 1 presence record for EMP-001, got %v", presResp)
	}
}

func TestHandleLogin_InvalidCredentials(t *testing.T) {
	resetLoginLimiter()
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	payload := map[string]string{
		"username": "non_existent_operator",
		"password": "wrong_password_123",
	}
	body, _ := json.Marshal(payload)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", bytes.NewReader(body))
	rec := httptest.NewRecorder()

	server.handleLogin(rec, req)

	// Since db is nil, service unavailable or 401
	if rec.Code != http.StatusServiceUnavailable && rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected HTTP 503 or 401 on login without db, got %d", rec.Code)
	}
}

func TestCrossSiteAccess_Negative(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	bnfOperatorClaims := &UserClaims{
		UserID:   "op-bnf-01",
		FullName: "BNF Operator",
		Role:     "factory_operator",
		SiteIDs:  []string{"11111111-1111-1111-1111-111111111111"},
	}

	req := httptest.NewRequest(http.MethodGet, "/api/v1/sites/22222222-2222-2222-2222-222222222222/cameras", nil)
	ctx := context.WithValue(req.Context(), "user_claims", bnfOperatorClaims)
	req = req.WithContext(ctx)

	// AuthorizeSiteAccess should reject access to RNF site
	err := server.AuthorizeSiteAccess(req, "22222222-2222-2222-2222-222222222222")
	if err == nil {
		t.Fatalf("expected error: cross-site access violation for BNF operator accessing RNF, got nil")
	}

	if !strings.Contains(err.Error(), "forbidden: user not authorized for site") {
		t.Fatalf("unexpected error message: %v", err)
	}
}

func TestHandleLogoutFailsClosedWithoutDB(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test-key")
	r := httptest.NewRequest("POST", "/", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "op", RegisteredClaims: jwt.RegisteredClaims{ID: "session"}}))
	w := httptest.NewRecorder()
	s.handleLogout(w, r)
	if w.Code != 503 {
		t.Fatal("unconfirmed logout reported success")
	}
}

func TestAuthMiddleware_ServiceTokenDeniedWith403OnOperatorAndAdminRoutes(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	server.SetTokenSigningKey("dedicated_signing_key_32bytes_001")
	configuredServiceToken := "scoped_service_worker_token_order3_secure"
	server.SetWorkerSharedToken(configuredServiceToken)
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	operatorAndAdminEndpoints := []struct {
		name   string
		method string
		path   string
		body   string
	}{
		{"SitesList", http.MethodGet, "/api/v1/sites", ""},
		{"CamerasList", http.MethodGet, "/api/v1/cameras", ""},
		{"ZonesList", http.MethodGet, "/api/v1/zones", ""},
		{"EventsList", http.MethodGet, "/api/v1/events", ""},
		{"AlertsInbox", http.MethodGet, "/api/v1/alerts/inbox", ""},
		{"AlertAction", http.MethodPost, "/api/v1/alerts/actions", `{"action":"ACKNOWLEDGE"}`},
		{"WSTicket", http.MethodPost, "/api/v1/ws-ticket", `{}`},
		{"SiteCameraWebRTC", http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras/cam_1/webrtc", `{"sdp":"test"}`},
		{"SiteZoneActivity", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/zone-activity", ""},
		{"SiteShifts", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/shifts", ""},
		{"SiteZoneActivityHourly", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/zone-activity/hourly", ""},
		{"SiteZoneActivityShifts", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/zone-activity/shifts", ""},
		{"SiteResponseStats", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/response-stats", ""},
		{"SiteSafetyRules", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/safety/rules", ""},
		{"SiteSafetySignals", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/safety/signals", ""},
		{"SiteGateCounts", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/gate-counts", ""},
		{"SiteCameraGateLine", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras/cam_1/gate-line", ""},
		{"SiteCameraHeatmap", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras/cam_1/heatmap", ""},
		{"SiteIncidentAcknowledge", http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/incidents/evt_99/acknowledge", `{}`},
		{"SiteIncidentDismiss", http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/incidents/evt_99/dismiss", `{"reason":"test"}`},
	}

	for _, ep := range operatorAndAdminEndpoints {
		var req *http.Request
		if ep.body != "" {
			req = httptest.NewRequest(ep.method, ep.path, strings.NewReader(ep.body))
		} else {
			req = httptest.NewRequest(ep.method, ep.path, nil)
		}
		req.Header.Set("Authorization", "Bearer "+configuredServiceToken)
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)

		if rec.Code != http.StatusForbidden {
			t.Fatalf("[%s] expected HTTP 403 Forbidden for service token on %s %s, got %d (body: %s)",
				ep.name, ep.method, ep.path, rec.Code, rec.Body.String())
		}
		if !strings.Contains(rec.Body.String(), "forbidden: service token not permitted for operator or admin actions") {
			t.Fatalf("[%s] expected forbidden error message on %s, got: %s", ep.name, ep.path, rec.Body.String())
		}
	}

	// But service token MUST be accepted on worker ingestion route
	reqWorker := httptest.NewRequest(http.MethodPost, "/api/v1/edge/heartbeat", strings.NewReader(`{"site_id":"11111111-1111-1111-1111-111111111111","camera_id":"cam_1","fps":15.0}`))
	reqWorker.Header.Set("Authorization", "Bearer "+configuredServiceToken)
	recWorker := httptest.NewRecorder()
	mux.ServeHTTP(recWorker, reqWorker)
	if recWorker.Code == http.StatusForbidden || recWorker.Code == http.StatusUnauthorized {
		t.Fatalf("expected service token to be accepted on edge ingestion route, got %d: %s", recWorker.Code, recWorker.Body.String())
	}
}

func TestWorkerAuthMiddleware(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	configuredWorkerToken := "production_vault_worker_secret_9999"
	server.SetWorkerSharedToken(configuredWorkerToken)
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	// 1. Missing Authorization header -> 401
	reqUnauth := httptest.NewRequest(http.MethodPost, "/api/v1/edge/heartbeat", strings.NewReader(`{}`))
	recUnauth := httptest.NewRecorder()
	mux.ServeHTTP(recUnauth, reqUnauth)
	if recUnauth.Code != http.StatusUnauthorized {
		t.Fatalf("expected HTTP 401 on unauthenticated worker heartbeat, got %d", recUnauth.Code)
	}

	// 2. Invalid worker token -> 401
	reqBad := httptest.NewRequest(http.MethodPost, "/api/v1/edge/heartbeat", strings.NewReader(`{}`))
	reqBad.Header.Set("Authorization", "Bearer invalid_worker_token_xyz")
	recBad := httptest.NewRecorder()
	mux.ServeHTTP(recBad, reqBad)
	if recBad.Code != http.StatusUnauthorized {
		t.Fatalf("expected HTTP 401 on invalid worker token, got %d", recBad.Code)
	}

	// 3. Valid configured worker token -> passes auth middleware
	reqValid := httptest.NewRequest(http.MethodPost, "/api/v1/edge/heartbeat", strings.NewReader(`{"site_id":"11111111-1111-1111-1111-111111111111","camera_id":"cam_1","fps":15.0}`))
	reqValid.Header.Set("Authorization", "Bearer "+configuredWorkerToken)
	recValid := httptest.NewRecorder()
	mux.ServeHTTP(recValid, reqValid)
	if recValid.Code == http.StatusUnauthorized {
		t.Fatalf("expected worker auth to pass with valid token, got HTTP 401: %s", recValid.Body.String())
	}
}

func TestTokenSigningKey_Isolation(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "service_secret_key_32bytes_0001")
	server.SetTokenSigningKey("dedicated_operator_token_key_32b")
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	// Sign a token using the wrong key (e.g. service_secret_key)
	claims := &UserClaims{
		UserID:    "operator_01",
		FullName:  "Test Operator",
		Role:      "factory_operator",
		SiteIDs:   []string{"11111111-1111-1111-1111-111111111111"},
		TokenType: "access",
		RegisteredClaims: jwt.RegisteredClaims{
			ID:        "token_isolation_test_01",
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(1 * time.Hour)),
		},
	}
	wrongToken, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte("service_secret_key_32bytes_0001"))
	if err != nil {
		t.Fatalf("failed to sign token: %v", err)
	}

	req := httptest.NewRequest(http.MethodGet, "/api/v1/sites", nil)
	req.Header.Set("Authorization", "Bearer "+wrongToken)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("expected HTTP 401 on token signed with wrong key, got %d", rec.Code)
	}

	// Sign a token with dedicated operator key -> passes auth middleware
	correctToken, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte("dedicated_operator_token_key_32b"))
	if err != nil {
		t.Fatalf("failed to sign token: %v", err)
	}

	reqCorrect := httptest.NewRequest(http.MethodGet, "/api/v1/sites", nil)
	reqCorrect.Header.Set("Authorization", "Bearer "+correctToken)
	recCorrect := httptest.NewRecorder()
	mux.ServeHTTP(recCorrect, reqCorrect)

	if recCorrect.Code == http.StatusUnauthorized {
		t.Fatalf("expected HTTP 200/non-401 with dedicated token key, got %d: %s", recCorrect.Code, recCorrect.Body.String())
	}
}

func TestIncidentMutation_OperatorAuditBinding(t *testing.T) {
	server := NewServer(nil, &incidentRecordingRepo{}, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	claims := &UserClaims{
		UserID:   "op_uuid_9999",
		FullName: "Ahmad Safety Lead",
		Role:     "operator",
		SiteIDs:  []string{"11111111-1111-1111-1111-111111111111"},
	}

	// 1. handleIncidentAction binds operator identity and does NOT hardcode "system_operator"
	req := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/incidents/evt_99/acknowledge", strings.NewReader(`{}`))
	ctx := context.WithValue(req.Context(), "user_claims", claims)
	req = req.WithContext(ctx)
	rec := httptest.NewRecorder()

	server.handleIncidentAction(rec, req, "11111111-1111-1111-1111-111111111111", "evt_99", "ACKNOWLEDGE")

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200, got %d: %s", rec.Code, rec.Body.String())
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}

	if resp["acknowledged_by"] != "Ahmad Safety Lead" {
		t.Fatalf("expected acknowledged_by 'Ahmad Safety Lead', got %v", resp["acknowledged_by"])
	}
	if resp["operator_id"] != "op_uuid_9999" {
		t.Fatalf("expected operator_id 'op_uuid_9999', got %v", resp["operator_id"])
	}

	// 2. handleIncidentAction rejects calls with no claims (or missing UserID) with 401
	reqUnauth := httptest.NewRequest(http.MethodPost, "/api/v1/sites/11111111-1111-1111-1111-111111111111/incidents/evt_99/acknowledge", strings.NewReader(`{}`))
	recUnauth := httptest.NewRecorder()
	server.handleIncidentAction(recUnauth, reqUnauth, "11111111-1111-1111-1111-111111111111", "evt_99", "ACKNOWLEDGE")
	if recUnauth.Code != http.StatusUnauthorized {
		t.Fatalf("expected HTTP 401 on unauthenticated incident action, got %d", recUnauth.Code)
	}
}

func TestCrossSiteDirectEndpoints_Negative(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	bnfClaims := &UserClaims{
		UserID:   "op_bnf_01",
		FullName: "BNF Operator",
		Role:     "factory_operator",
		SiteIDs:  []string{"11111111-1111-1111-1111-111111111111"},
	}

	// 1. handleAlertAction rejects cross-site mutation (BNF operator mutates RNF site) with HTTP 403
	payload := `{"site_id":"22222222-2222-2222-2222-222222222222","event_id":"evt_rnf_01","action":"ACKNOWLEDGE"}`
	req1 := httptest.NewRequest(http.MethodPost, "/api/v1/alerts/actions", strings.NewReader(payload))
	req1 = req1.WithContext(context.WithValue(req1.Context(), "user_claims", bnfClaims))
	rec1 := httptest.NewRecorder()
	server.handleAlertAction(rec1, req1)
	if rec1.Code != http.StatusForbidden {
		t.Fatalf("handleAlertAction: expected HTTP 403 on cross-site mutation, got %d", rec1.Code)
	}

	// 2. handleAlertsInbox rejects cross-site inbox read with HTTP 403
	req2 := httptest.NewRequest(http.MethodGet, "/api/v1/alerts/inbox?site_id=22222222-2222-2222-2222-222222222222", nil)
	req2 = req2.WithContext(context.WithValue(req2.Context(), "user_claims", bnfClaims))
	rec2 := httptest.NewRecorder()
	server.handleAlertsInbox(rec2, req2)
	if rec2.Code != http.StatusForbidden {
		t.Fatalf("handleAlertsInbox: expected HTTP 403 on cross-site read, got %d", rec2.Code)
	}

	// 3. handleEvents rejects cross-site event query with HTTP 403
	req3 := httptest.NewRequest(http.MethodGet, "/api/v1/events?site_id=22222222-2222-2222-2222-222222222222", nil)
	req3 = req3.WithContext(context.WithValue(req3.Context(), "user_claims", bnfClaims))
	rec3 := httptest.NewRecorder()
	server.handleEvents(rec3, req3)
	if rec3.Code != http.StatusForbidden {
		t.Fatalf("handleEvents: expected HTTP 403 on cross-site query, got %d", rec3.Code)
	}

	// 4. handleCameras rejects cross-site camera query with HTTP 403
	req4 := httptest.NewRequest(http.MethodGet, "/api/v1/cameras?site_id=22222222-2222-2222-2222-222222222222", nil)
	req4 = req4.WithContext(context.WithValue(req4.Context(), "user_claims", bnfClaims))
	rec4 := httptest.NewRecorder()
	server.handleCameras(rec4, req4)
	if rec4.Code != http.StatusForbidden {
		t.Fatalf("handleCameras: expected HTTP 403 on cross-site query, got %d", rec4.Code)
	}

	// 5. handleZones rejects cross-site zone query with HTTP 403
	req5 := httptest.NewRequest(http.MethodGet, "/api/v1/zones?site_id=22222222-2222-2222-2222-222222222222", nil)
	req5 = req5.WithContext(context.WithValue(req5.Context(), "user_claims", bnfClaims))
	rec5 := httptest.NewRecorder()
	server.handleZones(rec5, req5)
	if rec5.Code != http.StatusForbidden {
		t.Fatalf("handleZones: expected HTTP 403 on cross-site query, got %d", rec5.Code)
	}
}

func TestHandleSites_FailClosedZeroSites(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// Operator with zero assigned sites
	zeroSiteClaims := &UserClaims{
		UserID:   "op_unassigned",
		FullName: "Unassigned Operator",
		Role:     "factory_operator",
		SiteIDs:  []string{},
	}

	req := httptest.NewRequest(http.MethodGet, "/api/v1/sites", nil)
	req = req.WithContext(context.WithValue(req.Context(), "user_claims", zeroSiteClaims))
	rec := httptest.NewRecorder()

	server.handleSites(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200, got %d", rec.Code)
	}

	var resp map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}

	meta, ok := resp["meta"].(map[string]interface{})
	if !ok || int(meta["total"].(float64)) != 0 {
		t.Fatalf("expected 0 sites for unassigned operator (fail-closed), got %v", meta)
	}
}

func TestRateLimiterMiddleware_XForwardedFor(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	var capturedIP string
	handler := server.RateLimiterMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		capturedIP = getClientIP(r)
		w.WriteHeader(http.StatusOK)
	}))

	req := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	req.RemoteAddr = "10.0.0.1:50000" // proxy IP
	req.Header.Set("X-Forwarded-For", "203.0.113.195, 10.0.0.1")

	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200, got %d", rec.Code)
	}
	if capturedIP != "10.0.0.1" {
		t.Fatalf("expected direct peer IP 10.0.0.1, ignoring spoofed X-Forwarded-For, got %s", capturedIP)
	}
}

type mockAuditCall struct {
	query string
	args  []driver.Value
}

type mockAuditDriver struct {
	mu         sync.Mutex
	calls      []mockAuditCall
	shouldFail bool
}

var (
	testMockAuditDriver     = &mockAuditDriver{}
	testMockAuditDriverOnce sync.Once
)

func (d *mockAuditDriver) Open(name string) (driver.Conn, error) {
	return &mockAuditConn{driver: d}, nil
}

type mockAuditConn struct {
	driver *mockAuditDriver
}

func (c *mockAuditConn) Prepare(query string) (driver.Stmt, error) {
	return &mockAuditStmt{conn: c, query: query}, nil
}

func (c *mockAuditConn) Close() error              { return nil }
func (c *mockAuditConn) Begin() (driver.Tx, error) { return &mockAuditTx{}, nil }

type mockAuditTx struct{}

func (t *mockAuditTx) Commit() error   { return nil }
func (t *mockAuditTx) Rollback() error { return nil }

type mockAuditStmt struct {
	conn  *mockAuditConn
	query string
}

func (s *mockAuditStmt) Close() error  { return nil }
func (s *mockAuditStmt) NumInput() int { return -1 }

func (s *mockAuditStmt) Exec(args []driver.Value) (driver.Result, error) {
	s.conn.driver.mu.Lock()
	defer s.conn.driver.mu.Unlock()
	s.conn.driver.calls = append(s.conn.driver.calls, mockAuditCall{
		query: s.query,
		args:  args,
	})
	if s.conn.driver.shouldFail {
		return nil, fmt.Errorf("simulated database audit write error")
	}
	return driver.RowsAffected(1), nil
}

func (s *mockAuditStmt) Query(args []driver.Value) (driver.Rows, error) {
	return nil, fmt.Errorf("query not implemented")
}

func TestAuditLogging_SystemAndOperatorActors(t *testing.T) {
	testMockAuditDriverOnce.Do(func() {
		sql.Register("mock_audit_driver", testMockAuditDriver)
	})

	mockDB, err := sql.Open("mock_audit_driver", "")
	if err != nil {
		t.Fatalf("failed to open mock audit db: %v", err)
	}
	defer mockDB.Close()

	testMockAuditDriver.mu.Lock()
	testMockAuditDriver.calls = nil
	testMockAuditDriver.shouldFail = false
	testMockAuditDriver.mu.Unlock()

	server := NewServer(mockDB, postgres.NewDBFromPool(mockDB), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	if server.AuditFailureCount() != 0 {
		t.Fatalf("expected initial audit failure count 0, got %d", server.AuditFailureCount())
	}

	// 1. Audit system actor (non-UUID actor ID like "system"):
	// Verifies: uID is nil (avoids FK violation on users table), actor_type = "system", actor_label = "system"
	server.LogAuditAction(context.Background(), "11111111-1111-1111-1111-111111111111", "system", "SYSTEM_STARTUP", "engine", map[string]interface{}{
		"subsystem": "video_ingestion",
	})

	testMockAuditDriver.mu.Lock()
	if len(testMockAuditDriver.calls) != 1 {
		t.Fatalf("expected 1 audit db call for system actor, got %d", len(testMockAuditDriver.calls))
	}
	sysCall := testMockAuditDriver.calls[0]
	testMockAuditDriver.mu.Unlock()

	// Arg 0: site_id, Arg 1: user_id (NULL), Arg 2: actor_type ("system"), Arg 3: actor_label ("system")
	if sysCall.args[1] != nil {
		t.Fatalf("expected user_id to be NULL (nil) for system actor to prevent FK crash, got %v", sysCall.args[1])
	}
	if sysCall.args[2] != "system" {
		t.Fatalf("expected actor_type 'system', got %v", sysCall.args[2])
	}
	if sysCall.args[3] != "system" {
		t.Fatalf("expected actor_label 'system', got %v", sysCall.args[3])
	}

	// 2. Audit real operator actor (UUID actor ID):
	// Verifies: uID is non-nil (bound to operator UUID), actor_type = "user", actor_label = operator name
	operatorUUID := "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
	server.LogAuditAction(context.Background(), "11111111-1111-1111-1111-111111111111", operatorUUID, "INCIDENT_MUTATION_ACKNOWLEDGE", "events", map[string]interface{}{
		"operator": "Ahmad Safety Lead",
		"reason":   "Cleared alarm",
	})

	testMockAuditDriver.mu.Lock()
	if len(testMockAuditDriver.calls) != 2 {
		t.Fatalf("expected 2 audit db calls after operator audit, got %d", len(testMockAuditDriver.calls))
	}
	opCall := testMockAuditDriver.calls[1]
	testMockAuditDriver.mu.Unlock()

	if opCall.args[1] == nil {
		t.Fatalf("expected user_id to be non-nil for real operator UUID")
	}
	strVal, ok := opCall.args[1].(string)
	if !ok || strVal != operatorUUID {
		t.Fatalf("expected user_id to be %s, got %v", operatorUUID, opCall.args[1])
	}
	if opCall.args[2] != "user" {
		t.Fatalf("expected actor_type 'user', got %v", opCall.args[2])
	}
	if opCall.args[3] != "Ahmad Safety Lead" {
		t.Fatalf("expected actor_label 'Ahmad Safety Lead', got %v", opCall.args[3])
	}

	// 3. Simulated audit failure: Verifies failure counter increments and is never silent
	testMockAuditDriver.mu.Lock()
	testMockAuditDriver.shouldFail = true
	testMockAuditDriver.mu.Unlock()

	server.LogAuditAction(context.Background(), "11111111-1111-1111-1111-111111111111", "system", "CRITICAL_ACTION", "subsystem", nil)

	if server.AuditFailureCount() != 1 {
		t.Fatalf("expected audit failure count to increment to 1 on failure, got %d", server.AuditFailureCount())
	}

	// Verify /metrics endpoint surfaces platform_audit_failures_total
	reqMetrics := httptest.NewRequest(http.MethodGet, "/metrics", nil)
	reqMetrics = reqMetrics.WithContext(context.WithValue(reqMetrics.Context(), "user_claims", &UserClaims{UserID: "admin-1", Role: "admin"}))
	recMetrics := httptest.NewRecorder()
	server.handleMetrics(recMetrics, reqMetrics)
	if !strings.Contains(recMetrics.Body.String(), "platform_audit_failures_total 1") {
		t.Fatalf("expected /metrics to contain 'platform_audit_failures_total 1', got:\n%s", recMetrics.Body.String())
	}
}

func TestDashboardMetrics_And_Exports(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mock := &fullMockRepo{
		mockCameraRepo: mockCameraRepo{
			registered: []*ports.Camera{
				{CameraID: "bnf_cam_01", SiteID: "11111111-1111-1111-1111-111111111111", Name: "BNF Cam 1", RTSPURL: "rtsp://mediamtx:8554/bnf_cam_01"},
			},
		},
		employees: []*ports.Employee{
			{EmployeeID: "EMP-001", SiteID: "11111111-1111-1111-1111-111111111111", FullName: "Ahmed", Department: "OPERATIONS", IsActive: true},
		},
	}
	server.SetPorts(mock, nil, nil, nil)

	// 1. Site Dashboard Metrics
	reqSiteMetrics := httptest.NewRequest(http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/dashboard/metrics", nil)
	recSiteMetrics := httptest.NewRecorder()
	server.handleSiteDashboardMetrics(recSiteMetrics, reqSiteMetrics, "11111111-1111-1111-1111-111111111111")
	// Without a database the dashboard must say so, never return invented zeros.
	// Real counters under row level security are covered by TestDashboardZonesAndExportSeeRealRowsUnderRLS.
	if recSiteMetrics.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected HTTP 503 for site dashboard metrics without a database, got %d", recSiteMetrics.Code)
	}

	// 2. Global Dashboard Metrics
	reqGlobalMetrics := httptest.NewRequest(http.MethodGet, "/api/v1/dashboard/metrics", nil)
	adminClaims := &UserClaims{
		UserID:  "00000000-0000-0000-0000-000000000001",
		Role:    "admin",
		SiteIDs: []string{"11111111-1111-1111-1111-111111111111"},
	}
	reqGlobalMetrics = reqGlobalMetrics.WithContext(context.WithValue(reqGlobalMetrics.Context(), "user_claims", adminClaims))
	recGlobalMetrics := httptest.NewRecorder()
	server.handleGlobalDashboardMetrics(recGlobalMetrics, reqGlobalMetrics)
	if recGlobalMetrics.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected HTTP 503 for global dashboard metrics without a database, got %d", recGlobalMetrics.Code)
	}

	// 3. Export Events CSV
	reqExportEvt := httptest.NewRequest(http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/events/export", nil)
	recExportEvt := httptest.NewRecorder()
	server.handleExportEvents(recExportEvt, reqExportEvt, "11111111-1111-1111-1111-111111111111")
	if recExportEvt.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for events export, got %d", recExportEvt.Code)
	}
	if ct := recExportEvt.Header().Get("Content-Type"); !bytes.Contains([]byte(ct), []byte("text/csv")) {
		t.Fatalf("expected Content-Type text/csv, got %s", ct)
	}
	if !bytes.Contains(recExportEvt.Body.Bytes(), []byte("event_type,severity,state")) {
		t.Fatalf("expected CSV header columns, got %s", recExportEvt.Body.String())
	}

	// 4. Export Employees CSV
	reqExportEmp := httptest.NewRequest(http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/employees/export", nil)
	recExportEmp := httptest.NewRecorder()
	server.handleExportEmployees(recExportEmp, reqExportEmp, "11111111-1111-1111-1111-111111111111")
	if recExportEmp.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for employees export, got %d", recExportEmp.Code)
	}
	if ct := recExportEmp.Header().Get("Content-Type"); !bytes.Contains([]byte(ct), []byte("text/csv")) {
		t.Fatalf("expected Content-Type text/csv, got %s", ct)
	}
	if !bytes.Contains(recExportEmp.Body.Bytes(), []byte("employee_id,site_id,full_name")) {
		t.Fatalf("expected CSV header columns, got %s", recExportEmp.Body.String())
	}
}

func TestHealthzRejectsNonReadMethods(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)
	for _, m := range []string{http.MethodTrace, http.MethodPost, http.MethodPut, http.MethodDelete, http.MethodPatch} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(m, "/healthz", nil))
		if rec.Code != http.StatusMethodNotAllowed {
			t.Fatalf("%s /healthz: expected 405, got %d", m, rec.Code)
		}
	}
}
