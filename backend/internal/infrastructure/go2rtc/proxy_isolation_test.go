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

func TestSessionStreamGetsAnH264FallbackUnlessSwitchedOff(t *testing.T) {
	for _, tc := range []struct {
		off  bool
		want int
	}{{false, 2}, {true, 1}} {
		var puts []string
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodPut {
				puts = append(puts, r.URL.Query().Get("src"))
				if len(puts) == 2 {
					w.WriteHeader(500) // a go2rtc without ffmpeg must not break the live view
					return
				}
			}
			if r.Method == http.MethodPost {
				_, _ = w.Write([]byte("answer-sdp"))
			}
		}))
		p := NewProxy(server.URL)
		p.h264Fallback = !tc.off
		got, err := p.ExchangeGuardedSDP(context.Background(), "sess_1", "rtsp://127.0.0.1:9/guarded", "offer")
		server.Close()
		if err != nil || got != "answer-sdp" || len(puts) != tc.want {
			t.Fatalf("off=%v puts=%v got=%q err=%v", tc.off, puts, got, err)
		}
		if !tc.off && puts[1] != "ffmpeg:sess_1#video=h264" {
			t.Fatalf("fallback source %q", puts[1])
		}
	}
}
