package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestMetricsRequiresAdmin(t *testing.T) {
	s := &Server{}
	for name, claims := range map[string]*UserClaims{"anonymous": nil, "operator": {UserID: "op", Role: "operator"}} {
		req := httptest.NewRequest(http.MethodGet, "/metrics", nil)
		if claims != nil {
			req = req.WithContext(context.WithValue(req.Context(), "user_claims", claims))
		}
		rec := httptest.NewRecorder()
		s.handleMetrics(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Errorf("%s: expected 403, got %d", name, rec.Code)
		}
	}
}

func TestMetricsRouteIsBehindAuth(t *testing.T) {
	mux := http.NewServeMux()
	(&Server{}).RegisterRoutes(mux)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /metrics must be 401, got %d", rec.Code)
	}
}

func TestValidCustomPath(t *testing.T) {
	for in, want := range map[string]bool{
		"": true, "/walkcam": true, "/cam/realmonitor?channel=1&subtype=0": true, "/Streaming/Channels/101": true,
		"/x -i /etc/passwd": false, "/x\ty": false, "/x\ny": false, "/x\r": false, " /x": false, "/x\x00": false, "/x\x7f": false,
	} {
		if got := validCustomPath(in); got != want {
			t.Errorf("validCustomPath(%q)=%v want %v", in, got, want)
		}
	}
}
