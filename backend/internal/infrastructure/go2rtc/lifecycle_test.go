package go2rtc

import (
	"context"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

func TestNegotiationFailureCleanupAndDisconnectInspection(t *testing.T) {
	var deleted atomic.Bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			if r.URL.Query().Get("src") != "session-test" {
				t.Error("wrong stream deletion")
			}
			deleted.Store(true)
			return
		}
		if r.Method == "POST" {
			w.WriteHeader(502)
			return
		}
		if r.Method == "GET" {
			w.Write([]byte(`{"consumers":[]}`))
			return
		}
	}))
	defer srv.Close()
	p := NewProxy(srv.URL)
	if _, e := p.ExchangeGuardedSDP(context.Background(), "session-test", "rtsp://relay/opaque", "offer"); e == nil {
		t.Fatal("failure accepted")
	}
	if !deleted.Load() {
		t.Fatal("producer not deleted")
	}
	if p.HasConsumers("session-test") {
		t.Fatal("disconnected session counted live")
	}
}
