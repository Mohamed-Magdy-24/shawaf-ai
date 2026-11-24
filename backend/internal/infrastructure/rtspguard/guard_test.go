package rtspguard

import (
	"strings"
	"testing"
)

func TestBlockRedirectBeforeDecoder(t *testing.T) {
	for _, v := range []string{"RTSP/1.0 302 Found\r\nLocation: rtsp://169.254.169.254/x\r\n\r\n", "RTSP/1.0 200 OK\r\nContent-Length: 44\r\n\r\na=control:rtsp://169.254.169.254/private\r\n"} {
		if _, e := filterResponse([]byte(v), "rtsp://10.0.0.1", "rtsp://guard/token"); e == nil {
			t.Fatal("unsafe response accepted")
		}
	}
}
func TestRewriteControlAndLength(t *testing.T) {
	out, e := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Base: rtsp://10.0.0.1/live/\r\nContent-Length: 0\r\n\r\na=control:rtsp://10.0.0.1/live/track1\r\n"), "rtsp://10.0.0.1", "rtsp://guard/token")
	if e != nil || !strings.Contains(string(out), "a=control:rtsp://guard/token/live/track1") {
		t.Fatal(e)
	}
}
func TestFixedIPOnly(t *testing.T) {
	g, e := New("127.0.0.1:0", "")
	if e != nil {
		t.Fatal(e)
	}
	defer g.Close()
	if _, e = g.Register("rtsp://camera.example/live"); e == nil {
		t.Fatal("hostname accepted")
	}
}
func TestResponseDoesNotRevealQueryToken(t *testing.T) {
	out, e := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Base: rtsp://10.0.0.1/private/path?token=secret\r\nContent-Length: 0\r\n\r\na=control:rtsp://10.0.0.1/private/path/track?token=secret\r\n"), "rtsp://10.0.0.1/private/path", "rtsp://relay/opaque")
	if e != nil {
		t.Fatal(e)
	}
	if strings.Contains(string(out), "secret") || strings.Contains(string(out), "private") {
		t.Fatal("upstream path/query leaked")
	}
}
func TestURLBearingResponseHeadersAreNotForwarded(t *testing.T) {
	remote := "rtsp://10.0.0.1/private"
	local := "rtsp://relay/opaque"
	for _, header := range []string{"RTP-Info", "Server", "Content-Title", "Content-Description", "X-Camera-URL", "WWW-Authenticate", "Public"} {
		raw := "RTSP/1.0 200 OK\r\nCSeq: 2\r\n" + header + ": url=" + remote + "?token=synthetic-secret\r\n\r\n"
		out, e := filterResponse([]byte(raw), remote, local)
		if e != nil {
			t.Fatal(header, e)
		}
		if strings.Contains(string(out), "synthetic-secret") || strings.Contains(string(out), "private") {
			t.Fatal(header, "leaked camera URL")
		}
	}
	for _, header := range []string{"Content-Base", "Content-Location"} {
		out, e := filterResponse([]byte("RTSP/1.0 200 OK\r\n"+header+": "+remote+"?token=synthetic-secret\r\n\r\n"), remote, local)
		if e != nil || strings.Contains(string(out), "synthetic-secret") || strings.Contains(string(out), "private") {
			t.Fatal(header, "not sanitized", e)
		}
	}
	if _, e := filterResponse([]byte("RTSP/1.0 200 OK\r\nLocation: "+remote+"?token=synthetic-secret\r\n\r\n"), remote, local); e == nil {
		t.Fatal("Location accepted")
	}
	for _, field := range []string{"s=", "i=", "u=", "e=", "p=", "a=x-vendor:"} {
		out, e := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Type: application/sdp\r\n\r\n"+field+remote+"?token=synthetic-secret\r\n"), remote, local)
		if e == nil && strings.Contains(string(out), "synthetic-secret") {
			t.Fatal("SDP disclosure", field)
		}
	}
}

func TestSDPUserinfoURLsFailClosed(t *testing.T) {
	for _, field := range []string{"a=control:", "a=x-vendor:", "o="} {
		raw := "RTSP/1.0 200 OK\r\nContent-Type: application/sdp\r\n\r\n" + field + "rtsp://user:synthetic-secret@10.0.0.1/private/track\r\n"
		out, e := filterResponse([]byte(raw), "rtsp://10.0.0.1/private", "rtsp://relay/opaque")
		if e == nil && strings.Contains(string(out), "synthetic-secret") {
			t.Fatal("userinfo leaked", field)
		}
	}
}
