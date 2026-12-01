package go2rtc

import (
	"context"
	"net/http"
	"net/http/httptest"
	"reflect"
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

func TestSessionStreamRegistersCameraAndConverterInOneRequest(t *testing.T) {
	for _, tc := range []struct {
		off  bool
		want []string
	}{
		{false, []string{"rtsp://127.0.0.1:9/guarded", "ffmpeg:rtsp://127.0.0.1:9/guarded#video=h264"}},
		{true, []string{"rtsp://127.0.0.1:9/guarded"}},
	} {
		var puts [][]string
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodPut {
				puts = append(puts, r.URL.Query()["src"])
			}
			if r.Method == http.MethodPost {
				_, _ = w.Write([]byte("answer-sdp"))
			}
		}))
		p := NewProxy(server.URL)
		p.h264Fallback = !tc.off
		got, err := p.ExchangeGuardedSDP(context.Background(), "sess_1", "rtsp://127.0.0.1:9/guarded", "offer")
		server.Close()
		// A second PUT for the same stream name would replace the camera source, so there must be exactly one.
		if err != nil || got != "answer-sdp" || len(puts) != 1 || !reflect.DeepEqual(puts[0], tc.want) {
			t.Fatalf("off=%v puts=%v got=%q err=%v", tc.off, puts, got, err)
		}
	}
}
