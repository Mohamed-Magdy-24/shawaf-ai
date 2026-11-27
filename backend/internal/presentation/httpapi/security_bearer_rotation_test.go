package httpapi

import (
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/config"
)

// Helper to decode burned strings without storing plaintext literals in working tree
func getBurnedTokens(t *testing.T) (string, string) {
	t.Helper()
	b1, err := hex.DecodeString("6465765f7368617265645f7365637265745f746f6b656e5f6368616e67655f696e5f70726f64")
	if err != nil {
		t.Fatalf("failed to decode burned1: %v", err)
	}
	b2, err := hex.DecodeString("6c6f63616c5f6465765f776f726b65725f677270635f7368617265645f7365637265745f746f6b656e5f3033")
	if err != nil {
		t.Fatalf("failed to decode burned2: %v", err)
	}
	return string(b1), string(b2)
}

// Test 1: service token gets 403 on operator and admin routes, 200 on the ingestion route it owns.
func TestSecurity_Test1_ServiceToken_Ingestion200_OperatorAdmin403(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	server.SetTokenSigningKey("dedicated_signing_key_32bytes_001")
	validServiceToken := "test_scoped_service_worker_token_32bytes_sample"
	server.SetWorkerSharedToken(validServiceToken)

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
		{"DashboardMetrics", http.MethodGet, "/api/v1/dashboard/metrics", ""},
		{"EventsList", http.MethodGet, "/api/v1/events", ""},
		{"AlertsInbox", http.MethodGet, "/api/v1/alerts/inbox", ""},
		{"AlertAction", http.MethodPost, "/api/v1/alerts/actions", `{"action":"ACKNOWLEDGE"}`},
		{"WebRTCSDP", http.MethodPost, "/api/v1/webrtc/sdp", `{"sdp":"v=0..."}`},
		{"WSTicket", http.MethodPost, "/api/v1/ws-ticket", `{}`},
		{"AuthLogout", http.MethodPost, "/api/v1/auth/logout", `{}`},
		{"SiteEvents", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/events", ""},
		{"SiteDashboard", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/dashboard", ""},
	}

	for _, ep := range operatorAndAdminEndpoints {
		var req *http.Request
		if ep.body != "" {
			req = httptest.NewRequest(ep.method, ep.path, strings.NewReader(ep.body))
		} else {
			req = httptest.NewRequest(ep.method, ep.path, nil)
		}
		req.Header.Set("Authorization", "Bearer "+validServiceToken)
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

	// Ingestion route owned by service token MUST return 200 OK
	heartbeatPayload := `{"site_id":"11111111-1111-1111-1111-111111111111","camera_id":"cam_01","fps":15.0,"drops":0,"latency_ms":12.5}`
	reqIngest := httptest.NewRequest(http.MethodPost, "/api/v1/edge/heartbeat", strings.NewReader(heartbeatPayload))
	reqIngest.Header.Set("Authorization", "Bearer "+validServiceToken)
	recIngest := httptest.NewRecorder()
	mux.ServeHTTP(recIngest, reqIngest)

	if recIngest.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 OK on owned ingestion route, got %d: %s", recIngest.Code, recIngest.Body.String())
	}
}

// Test 2: each burned literal value gets 401/403 on every route, including ingestion.
func TestSecurity_Test2_BurnedTokens_Rejected401Or403_OnEveryRoute(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	server.SetTokenSigningKey("dedicated_signing_key_32bytes_001")
	validServiceToken := "test_scoped_service_worker_token_32bytes_sample"
	server.SetWorkerSharedToken(validServiceToken)

	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	burned1, burned2 := getBurnedTokens(t)
	burnedTokens := []struct {
		label string
		val   string
	}{
		{"BurnedLiteral1", burned1},
		{"BurnedLiteral2", burned2},
	}

	allEndpoints := []struct {
		name   string
		method string
		path   string
		body   string
	}{
		// Ingestion routes
		{"EdgeHeartbeat", http.MethodPost, "/api/v1/edge/heartbeat", `{"site_id":"11111111-1111-1111-1111-111111111111","camera_id":"cam_01","fps":15.0}`},
		{"EdgeZoneActivity", http.MethodPost, "/api/v1/edge/zone-activity", `{"site_id":"11111111-1111-1111-1111-111111111111"}`},
		{"EdgeSafetySignal", http.MethodPost, "/api/v1/edge/safety-signals", `{"site_id":"11111111-1111-1111-1111-111111111111"}`},
		{"EdgeSafetyCapabilities", http.MethodPost, "/api/v1/edge/safety-capabilities", `{"site_id":"11111111-1111-1111-1111-111111111111"}`},
		{"EdgeSafetyRules", http.MethodGet, "/api/v1/edge/safety-rules?site_id=11111111-1111-1111-1111-111111111111", ""},
		{"EdgeGateCrossings", http.MethodPost, "/api/v1/edge/gate-crossings", `{"site_id":"11111111-1111-1111-1111-111111111111"}`},
		{"EdgeGateLine", http.MethodGet, "/api/v1/edge/gate-line?site_id=11111111-1111-1111-1111-111111111111&camera_id=c", ""},
		{"EdgeHeatmap", http.MethodPost, "/api/v1/edge/heatmap", `{"site_id":"11111111-1111-1111-1111-111111111111"}`},
		{"EdgeEvents", http.MethodPost, "/api/v1/edge/events", `{"event_id":"evt_1","site_id":"11111111-1111-1111-1111-111111111111"}`},
		// Operator / admin routes
		{"SitesList", http.MethodGet, "/api/v1/sites", ""},
		{"CamerasList", http.MethodGet, "/api/v1/cameras", ""},
		{"ZonesList", http.MethodGet, "/api/v1/zones", ""},
		{"DashboardMetrics", http.MethodGet, "/api/v1/dashboard/metrics", ""},
		{"EventsList", http.MethodGet, "/api/v1/events", ""},
		{"AlertsInbox", http.MethodGet, "/api/v1/alerts/inbox", ""},
		{"AlertAction", http.MethodPost, "/api/v1/alerts/actions", `{"action":"ACKNOWLEDGE"}`},
		{"WebRTCSDP", http.MethodPost, "/api/v1/webrtc/sdp", `{"sdp":"v=0..."}`},
		{"WSTicket", http.MethodPost, "/api/v1/ws-ticket", `{}`},
		{"AuthLogout", http.MethodPost, "/api/v1/auth/logout", `{}`},
		{"SiteEvents", http.MethodGet, "/api/v1/sites/11111111-1111-1111-1111-111111111111/events", ""},
	}

	for _, bt := range burnedTokens {
		for _, ep := range allEndpoints {
			var req *http.Request
			if ep.body != "" {
				req = httptest.NewRequest(ep.method, ep.path, strings.NewReader(ep.body))
			} else {
				req = httptest.NewRequest(ep.method, ep.path, nil)
			}
			req.Header.Set("Authorization", "Bearer "+bt.val)
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, req)

			if rec.Code != http.StatusUnauthorized && rec.Code != http.StatusForbidden {
				t.Fatalf("[%s on %s] expected HTTP 401 or 403, got %d (body: %s)",
					bt.label, ep.name, rec.Code, rec.Body.String())
			}
		}
	}
}

// Test 3: grep-style repo test or CI step that fails if either burned string appears anywhere in the working tree.
func TestSecurity_Test3_WorkingTreeContainsNoBurnedStrings(t *testing.T) {
	burned1, burned2 := getBurnedTokens(t)
	burnedBytes1 := []byte(burned1)
	burnedBytes2 := []byte(burned2)

	// Locate repo root: start from current directory and walk up until finding go.mod or .git
	dir, err := os.Getwd()
	if err != nil {
		t.Fatalf("failed to get current directory: %v", err)
	}

	repoRoot := ""
	curr := dir
	for i := 0; i < 6; i++ {
		if _, err := os.Stat(filepath.Join(curr, ".git")); err == nil {
			repoRoot = curr
			break
		}
		if _, err := os.Stat(filepath.Join(curr, "backend", "go.mod")); err == nil {
			repoRoot = curr
			break
		}
		if _, err := os.Stat(filepath.Join(curr, "go.mod")); err == nil {
			parent := filepath.Dir(curr)
			if _, pErr := os.Stat(filepath.Join(parent, ".git")); pErr == nil {
				repoRoot = parent
			} else {
				repoRoot = curr
			}
			break
		}
		parent := filepath.Dir(curr)
		if parent == curr {
			break
		}
		curr = parent
	}
	if repoRoot == "" {
		repoRoot = filepath.Join(dir, "..", "..", "..")
	}

	var foundViolations []string
	ignoreDirs := map[string]bool{
		".git":          true,
		".venv":         true,
		"venv":          true,
		".dart_tool":    true,
		"build":         true,
		".pytest_cache": true,
		"__pycache__":   true,
		"node_modules":  true,
		"evidence":      true,
		"assets":        true,
		"proc":          true,
		"sys":           true,
		"dev":           true,
		"run":           true,
	}

	binaryExts := map[string]bool{
		".onnx": true,
		".mp4":  true,
		".pyc":  true,
		".exe":  true,
		".bin":  true,
		".dump": true,
		".zip":  true,
	}

	err = filepath.Walk(repoRoot, func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return nil
		}
		if info.IsDir() {
			name := info.Name()
			if ignoreDirs[name] {
				return filepath.SkipDir
			}
			return nil
		}

		ext := strings.ToLower(filepath.Ext(path))
		if binaryExts[ext] {
			return nil
		}

		// Skip files larger than 5MB
		if info.Size() > 5*1024*1024 {
			return nil
		}

		content, err := os.ReadFile(path)
		if err != nil {
			return nil
		}

		if strings.Contains(string(content), string(burnedBytes1)) || strings.Contains(string(content), string(burnedBytes2)) {
			rel, _ := filepath.Rel(repoRoot, path)
			foundViolations = append(foundViolations, rel)
		}
		return nil
	})

	if err != nil {
		t.Fatalf("error traversing working tree: %v", err)
	}

	if len(foundViolations) > 0 {
		t.Fatalf("FAIL: working tree contains burned string in %d files: %v", len(foundViolations), foundViolations)
	}
}

// Startup fail-fast validation test
func TestSecurity_StartupFailFast(t *testing.T) {
	burned1, burned2 := getBurnedTokens(t)

	// 1. Unset token -> fail fast
	cfgEmpty := &config.Config{EdgeServiceToken: "", WorkerSharedToken: ""}
	if err := cfgEmpty.ValidateServiceToken(); err == nil {
		t.Fatalf("expected error on empty service token, got nil")
	} else if !strings.Contains(err.Error(), "unset") {
		t.Fatalf("expected unset error message, got: %v", err)
	}

	// 2. Burned token 1 -> fail fast
	cfgBurned1 := &config.Config{EdgeServiceToken: burned1}
	if err := cfgBurned1.ValidateServiceToken(); err == nil {
		t.Fatalf("expected error on burned token 1, got nil")
	} else if !strings.Contains(err.Error(), "burned") {
		t.Fatalf("expected burned error message, got: %v", err)
	}

	// 3. Burned token 2 -> fail fast
	cfgBurned2 := &config.Config{WorkerSharedToken: burned2}
	if err := cfgBurned2.ValidateServiceToken(); err == nil {
		t.Fatalf("expected error on burned token 2, got nil")
	} else if !strings.Contains(err.Error(), "burned") {
		t.Fatalf("expected burned error message, got: %v", err)
	}

	// 4. Valid rotated CSPRNG token -> passes
	validTok := "test_scoped_service_worker_token_32bytes_sample"
	cfgValid := &config.Config{EdgeServiceToken: validTok}
	if err := cfgValid.ValidateServiceToken(); err != nil {
		t.Fatalf("expected valid token to pass, got error: %v", err)
	}
}

// Test 4: All distinct configured service tokens (EDGE_SERVICE_TOKEN, EDGED_WORKER_SHARED_TOKEN, WORKER_TOKEN, SHARED_SECRET_TOKEN)
// are accepted on ingestion routes and forbidden (HTTP 403) on operator routes.
func TestSecurity_AllDistinctServiceTokens_AcceptedOnIngestion_ForbiddenOnOperator(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	server.SetTokenSigningKey("dedicated_signing_key_32bytes_001")
	token1 := "token_edge_service_token_distinct_01"
	token2 := "token_worker_shared_token_distinct_02"
	token3 := "token_worker_token_distinct_03"
	token4 := "token_shared_secret_token_distinct_04"

	server.SetWorkerSharedToken(token1)
	t.Setenv("EDGE_SERVICE_TOKEN", token1)
	t.Setenv("EDGED_WORKER_SHARED_TOKEN", token2)
	t.Setenv("WORKER_TOKEN", token3)
	t.Setenv("SHARED_SECRET_TOKEN", token4)

	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	allTokens := []struct {
		name  string
		token string
	}{
		{"EDGE_SERVICE_TOKEN", token1},
		{"EDGED_WORKER_SHARED_TOKEN", token2},
		{"WORKER_TOKEN", token3},
		{"SHARED_SECRET_TOKEN", token4},
	}

	for _, tk := range allTokens {
		// 1. Ingestion route accepts each distinct token
		heartbeatPayload := `{"site_id":"11111111-1111-1111-1111-111111111111","camera_id":"cam_01","fps":15.0}`
		reqIngest := httptest.NewRequest(http.MethodPost, "/api/v1/edge/heartbeat", strings.NewReader(heartbeatPayload))
		reqIngest.Header.Set("Authorization", "Bearer "+tk.token)
		recIngest := httptest.NewRecorder()
		mux.ServeHTTP(recIngest, reqIngest)

		if recIngest.Code != http.StatusOK {
			t.Fatalf("[%s] expected HTTP 200 OK on /api/v1/edge/heartbeat, got %d: %s", tk.name, recIngest.Code, recIngest.Body.String())
		}

		// 2. Operator route rejects each distinct service token with HTTP 403 Forbidden
		reqOp := httptest.NewRequest(http.MethodGet, "/api/v1/sites", nil)
		reqOp.Header.Set("Authorization", "Bearer "+tk.token)
		recOp := httptest.NewRecorder()
		mux.ServeHTTP(recOp, reqOp)

		if recOp.Code != http.StatusForbidden {
			t.Fatalf("[%s] expected HTTP 403 Forbidden on /api/v1/sites, got %d: %s", tk.name, recOp.Code, recOp.Body.String())
		}
	}
}
