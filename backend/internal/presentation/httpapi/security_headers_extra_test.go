package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAPIResponsesAreNotCachedAndSendNoReferrer(t *testing.T) {
	s := &Server{}
	h := s.SecurityHeadersMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", "/api/v1/sites", nil))
	if w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("cache-control %q", w.Header().Get("Cache-Control"))
	}
	if w.Header().Get("Referrer-Policy") != "no-referrer" {
		t.Fatal("referrer policy missing")
	}
	w = httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", "/healthz", nil))
	if w.Header().Get("Cache-Control") != "" {
		t.Fatal("health check should not be forced")
	}
}
