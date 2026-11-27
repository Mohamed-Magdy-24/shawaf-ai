package httpapi

import (
	"net/http/httptest"
	"testing"
)

func TestClientIPBelievesForwardedForOnlyFromTrustedProxy(t *testing.T) {
	req := func(remote, xff string) string {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = remote
		if xff != "" {
			r.Header.Set("X-Forwarded-For", xff)
		}
		return getClientIP(r)
	}
	t.Setenv("EDGED_TRUST_PROXY", "")
	if got := req("172.20.0.5:4000", "9.9.9.9"); got != "172.20.0.5" {
		t.Fatalf("proxy header must be ignored by default, got %s", got)
	}
	t.Setenv("EDGED_TRUST_PROXY", "true")
	if got := req("172.20.0.5:4000", "6.6.6.6, 192.168.1.40"); got != "192.168.1.40" {
		t.Fatalf("want the address the proxy appended, got %s", got)
	}
	if got := req("203.0.113.9:4000", "192.168.1.40"); got != "203.0.113.9" {
		t.Fatalf("a public peer is not a proxy, got %s", got)
	}
	if got := req("172.20.0.5:4000", "not-an-ip"); got != "172.20.0.5" {
		t.Fatalf("garbage header falls back to the peer, got %s", got)
	}
}
