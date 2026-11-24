package rtspguard

import (
	"fmt"
	"net/url"
	"regexp"
	"strings"
	"testing"
)

func TestBlockRedirectBeforeDecoder(t *testing.T) {
	for _, v := range []string{"RTSP/1.0 302 Found\r\nLocation: rtsp://169.254.169.254/x\r\n\r\n", "RTSP/1.0 200 OK\r\nContent-Type: application/sdp\r\nContent-Length: 44\r\n\r\na=control:rtsp://169.254.169.254/private\r\n"} {
		if _, e := filterResponse([]byte(v), "rtsp://10.0.0.1", "rtsp://guard/token"); e == nil {
			t.Fatal("unsafe response accepted")
		}
	}
}
func TestRewriteControlAndLength(t *testing.T) {
	out, e := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Base: rtsp://10.0.0.1/live/\r\nContent-Type: application/sdp\r\nContent-Length: 0\r\n\r\na=control:rtsp://10.0.0.1/live/track1\r\n"), "rtsp://10.0.0.1", "rtsp://guard/token")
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
	out, e := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Base: rtsp://10.0.0.1/private/path?token=secret\r\nContent-Type: application/sdp\r\nContent-Length: 0\r\n\r\na=control:rtsp://10.0.0.1/private/path/track?token=secret\r\n"), "rtsp://10.0.0.1/private/path", "rtsp://relay/opaque")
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

func TestDahuaControlsAndDefaultPort(t *testing.T) {
	remote, _ := url.Parse("rtsp://10.10.10.110/cam/realmonitor?channel=1&subtype=0")
	for _, raw := range []string{
		"rtsp://10.10.10.110:554/cam/realmonitor?channel=1&subtype=0&unicast=true/trackID=0",
		"rtsp://10.10.10.110/cam/realmonitor?channel=1&subtype=0&unicast=true/trackID=0",
		"rtsp://10.10.10.110:554/cam/realmonitor/trackID=0?channel=1&subtype=0",
	} {
		u, err := validatedControl(raw, remote)
		if err != nil || !strings.Contains(u.String(), "trackID=0") {
			t.Fatal(raw, err)
		}
	}
	for _, raw := range []string{"rtsp://10.10.10.110:555/cam/realmonitor", "rtsp://10.10.10.110/cam/realmonitor-other", "rtsp://user:pass@10.10.10.110/cam/realmonitor", "rtsp://10.10.10.110/cam/realmonitor/../config", "rtsp://10.10.10.110/cam/realmonitor/%252e%252e/config", "../config"} {
		if _, err := validatedControl(raw, remote); err == nil {
			t.Fatal("unsafe control accepted", raw)
		}
	}
	out, err := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Base: rtsp://10.10.10.110:554/cam/realmonitor?channel=1&subtype=0\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1;mode=\"play\";source=10.10.10.110\r\n\r\n"), remote.String(), "rtsp://relay/token")
	if err != nil || strings.Contains(string(out), "10.10.10.110") || !strings.Contains(string(out), "mode=play") {
		t.Fatal(string(out), err)
	}
}
func TestNonSDPBodyDropped(t *testing.T) {
	for _, contentType := range []string{"", "Content-Type: text/plain\r\n", "Content-Type: application/json\r\n"} {
		out, err := filterResponse([]byte("RTSP/1.0 200 OK\r\n"+contentType+"\r\nrtsp://10.10.10.110/private?secret=secret"), "rtsp://10.10.10.110/private", "rtsp://relay/token")
		if err != nil || strings.Contains(string(out), "secret") || !strings.Contains(string(out), "Content-Length: 0") {
			t.Fatal(string(out), err)
		}
	}
}
func TestSDPMetadataAddressesAndCaseAreRemoved(t *testing.T) {
	body := "v=0\r\nO=Camera 1 1 IN IP4 10.10.10.110\r\ns=10.10.10.110\r\nC=IN IP4 10.10.10.110\r\nI=private\r\nU=private\r\nE=private\r\nP=private\r\nA=tool:10.10.10.110\r\nA=X-camera:10.10.10.110\r\nt=0 0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:*\r\n"
	out, err := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Type: application/sdp\r\n\r\n"+body), "rtsp://10.10.10.110/private", "rtsp://relay/token")
	if err != nil || strings.Contains(string(out), "10.10.10.110") || strings.Contains(string(out), "private") || !strings.Contains(string(out), "H264/90000") {
		t.Fatal(string(out), err)
	}
}
func TestTraversalRejectedAtLease(t *testing.T) {
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	for _, path := range []string{"/../private", "/%2e%2e/private", "/%252e%252e/private", "/ok/./private", "/ok%5cprivate"} {
		if _, err := g.Register("rtsp://127.0.0.1" + path); err == nil {
			t.Fatal("unsafe path accepted", path)
		}
	}
}

func TestVendorTransportVariants(t *testing.T) {
	for _, raw := range []string{
		`RTP/AVP/TCP;unicast;interleaved=0;mode="play";source=10.10.10.110;vendor=value;vendor-flag`,
		`RTP/AVP;unicast;interleaved=0-1;destination=10.10.10.110;x-debug=synthetic-secret`,
		`RTP/AVP;interleaved=0`,
	} {
		out, err := safeTransport(raw)
		if err != nil || !strings.HasPrefix(out, "RTP/AVP/TCP;") || strings.Contains(out, "10.10.10.110") || strings.Contains(out, "vendor") || strings.Contains(out, "synthetic-secret") {
			t.Fatal(out, err)
		}
	}
	for _, raw := range []string{`RTP/AVP;unicast;client_port=4000-4001`, `RTP/AVP;interleaved=invalid`, `RTP/AVP/UDP;interleaved=0-1`} {
		if _, err := safeTransport(raw); err == nil {
			t.Fatal("non-TCP accepted", raw)
		}
	}
}
func TestSDPTypeWithParameters(t *testing.T) {
	for _, value := range []string{"application/sdp; charset=utf-8", "Application/SDP ;charset=UTF-8", "application/sdp"} {
		out, err := filterResponse([]byte("RTSP/1.0 200 OK\r\nContent-Type: "+value+"\r\n\r\nv=0\r\ns=Camera\r\nt=0 0\r\n"), "rtsp://10.10.10.110/live", "rtsp://relay/key")
		if err != nil || !strings.Contains(string(out), "v=0\r\n") || !strings.Contains(string(out), "Content-Type: application/sdp\r\n") {
			t.Fatal(string(out), err)
		}
	}
}
func TestRejectionCodesNeverContainExternalText(t *testing.T) {
	for _, message := range []string{"rtsp://user:synthetic-secret@10.10.10.110/live", "invalid channels", "unsafe media control"} {
		code := rejectionCode(fmt.Errorf("%s", message))
		if !regexp.MustCompile(`^[a-z_]+$`).MatchString(code) || strings.Contains(code, "secret") || strings.Contains(code, "10.10") {
			t.Fatal("unsafe diagnostic", code)
		}
	}
}
