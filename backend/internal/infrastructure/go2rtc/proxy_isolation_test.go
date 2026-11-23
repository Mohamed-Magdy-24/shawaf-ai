package go2rtc

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestProxyOnlyUsesTenantScopedStream(t *testing.T) {
	calls := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		if got := r.URL.Query().Get("src"); got != "site_site-a_cam_shared" {
			t.Errorf("cross-site candidate %q", got)
		}
		w.WriteHeader(404)
	}))
	defer server.Close()
	_, err := NewProxy(server.URL).ExchangeSDPStream(context.Background(), "site-a", "shared", "main", "test-offer")
	if err == nil || calls != 1 {
		t.Fatalf("fallback used or false success: calls=%d err=%v", calls, err)
	}
}
