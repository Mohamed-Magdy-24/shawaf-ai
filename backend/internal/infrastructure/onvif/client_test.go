package onvif

import (
	"context"
	"encoding/base64"
	"encoding/xml"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

// fakeCamera answers the ONVIF calls like a Hikvision unit would: the clock is an hour off, calls need a
// valid password digest, and it advertises its own internal address in the stream URI.
func fakeCamera(t *testing.T, password string, skew time.Duration) (*httptest.Server, *Client) {
	t.Helper()
	var srv *httptest.Server
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		body := string(raw)
		w.Header().Set("Content-Type", "application/soap+xml")
		env := func(inner string) string {
			return `<?xml version="1.0"?><env:Envelope xmlns:env="http://www.w3.org/2003/05/soap-envelope"><env:Body>` + inner + `</env:Body></env:Envelope>`
		}
		if strings.Contains(body, "GetSystemDateAndTime") {
			n := time.Now().UTC().Add(skew)
			io.WriteString(w, env(`<tds:GetSystemDateAndTimeResponse xmlns:tds="x"><tds:SystemDateAndTime><tt:UTCDateTime xmlns:tt="y"><tt:Time><tt:Hour>`+strconv.Itoa(n.Hour())+`</tt:Hour><tt:Minute>`+strconv.Itoa(n.Minute())+`</tt:Minute><tt:Second>`+strconv.Itoa(n.Second())+`</tt:Second></tt:Time><tt:Date><tt:Year>`+strconv.Itoa(n.Year())+`</tt:Year><tt:Month>`+strconv.Itoa(int(n.Month()))+`</tt:Month><tt:Day>`+strconv.Itoa(n.Day())+`</tt:Day></tt:Date></tt:UTCDateTime></tds:SystemDateAndTime></tds:GetSystemDateAndTimeResponse>`))
			return
		}
		if !validDigest(body, password, skew) {
			w.WriteHeader(http.StatusBadRequest)
			io.WriteString(w, env(`<env:Fault><env:Reason><env:Text>Sender not Authorized</env:Text></env:Reason></env:Fault>`))
			return
		}
		switch {
		case strings.Contains(body, "GetDeviceInformation"):
			io.WriteString(w, env(`<tds:GetDeviceInformationResponse xmlns:tds="x"><tds:Manufacturer>HIKVISION</tds:Manufacturer><tds:Model>DS-2CD2143G2</tds:Model><tds:FirmwareVersion>V5.7</tds:FirmwareVersion></tds:GetDeviceInformationResponse>`))
		case strings.Contains(body, "GetCapabilities"):
			// the camera names another machine; the client must keep using the host it was given
			io.WriteString(w, env(`<tds:GetCapabilitiesResponse xmlns:tds="x"><tds:Capabilities><tt:Media xmlns:tt="y"><tt:XAddr>http://10.9.9.9:80/onvif/Media</tt:XAddr></tt:Media></tds:Capabilities></tds:GetCapabilitiesResponse>`))
		case strings.Contains(body, "GetProfiles"):
			if r.URL.Path != "/onvif/Media" {
				t.Errorf("media service called on %s", r.URL.Path)
			}
			io.WriteString(w, env(`<trt:GetProfilesResponse xmlns:trt="x"><trt:Profiles token="Profile_1"><tt:Name xmlns:tt="y">main</tt:Name><tt:VideoEncoderConfiguration xmlns:tt="y"><tt:Encoding>H265</tt:Encoding><tt:Resolution><tt:Width>2560</tt:Width><tt:Height>1440</tt:Height></tt:Resolution></tt:VideoEncoderConfiguration></trt:Profiles><trt:Profiles token="Profile_2"><tt:Name xmlns:tt="y">sub</tt:Name><tt:VideoEncoderConfiguration xmlns:tt="y"><tt:Encoding>H264</tt:Encoding><tt:Resolution><tt:Width>640</tt:Width><tt:Height>360</tt:Height></tt:Resolution></tt:VideoEncoderConfiguration></trt:Profiles></trt:GetProfilesResponse>`))
		case strings.Contains(body, "GetStreamUri"):
			path := "/Streaming/Channels/102"
			if strings.Contains(body, "Profile_1") {
				path = "/Streaming/Channels/101"
			}
			io.WriteString(w, env(`<trt:GetStreamUriResponse xmlns:trt="x"><trt:MediaUri><tt:Uri xmlns:tt="y">rtsp://192.168.1.64:554`+path+`?transportmode=unicast</tt:Uri></trt:MediaUri></trt:GetStreamUriResponse>`))
		}
	}))
	t.Cleanup(srv.Close)
	host, port, _ := net.SplitHostPort(strings.TrimPrefix(srv.URL, "http://"))
	p, _ := strconv.Atoi(port)
	c := NewClient(host, p, "admin", password, 3*time.Second)
	return srv, c
}

func validDigest(body, password string, skew time.Duration) bool {
	var h struct {
		Nonce   string `xml:"Header>Security>UsernameToken>Nonce"`
		Created string `xml:"Header>Security>UsernameToken>Created"`
		Digest  string `xml:"Header>Security>UsernameToken>Password"`
	}
	if xml.Unmarshal([]byte(body), &h) != nil {
		return false
	}
	nonce, err := base64.StdEncoding.DecodeString(h.Nonce)
	if err != nil {
		return false
	}
	created, err := time.Parse("2006-01-02T15:04:05Z", h.Created)
	if err != nil || created.Sub(time.Now().UTC().Add(skew)).Abs() > 5*time.Second {
		return false // the camera checks the timestamp against its own clock
	}
	return h.Digest == PasswordDigest(nonce, h.Created, password)
}

func TestDiscoverListsProfilesAndKeepsTheOperatorsHost(t *testing.T) {
	_, c := fakeCamera(t, "s3cret!", time.Hour) // the camera clock is an hour ahead: the client must correct for it
	res, err := c.Discover(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if res.Device.Manufacturer != "HIKVISION" || res.Device.Model != "DS-2CD2143G2" {
		t.Fatalf("device: %+v", res.Device)
	}
	if len(res.Streams) != 2 {
		t.Fatalf("streams: %+v", res.Streams)
	}
	m, s := res.Streams[0], res.Streams[1]
	if m.Codec != "H265" || m.Width != 2560 || m.RTSPPath != "/Streaming/Channels/101?transportmode=unicast" || m.RTSPPort != 554 {
		t.Fatalf("main: %+v", m)
	}
	if s.Codec != "H264" || s.RTSPPath != "/Streaming/Channels/102?transportmode=unicast" {
		t.Fatalf("sub: %+v", s)
	}
}

func TestWrongPasswordIsReportedAsAuthFailure(t *testing.T) {
	_, c := fakeCamera(t, "right", 0)
	c.Password = "wrong"
	if _, err := c.Discover(context.Background()); err != ErrAuth {
		t.Fatalf("want ErrAuth, got %v", err)
	}
}

func TestUnreachableCameraFailsFast(t *testing.T) {
	c := NewClient("127.0.0.1", 1, "a", "b", 500*time.Millisecond)
	start := time.Now()
	if _, err := c.Discover(context.Background()); err == nil || time.Since(start) > 3*time.Second {
		t.Fatalf("err=%v took=%v", err, time.Since(start))
	}
}

func TestRedirectIsNotFollowed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://169.254.169.254/", http.StatusFound)
	}))
	defer srv.Close()
	host, port, _ := net.SplitHostPort(strings.TrimPrefix(srv.URL, "http://"))
	p, _ := strconv.Atoi(port)
	if _, err := NewClient(host, p, "a", "b", time.Second).Discover(context.Background()); err == nil {
		t.Fatal("a redirect must be an error, not followed")
	}
}

func TestPasswordDigestMatchesTheSpecExample(t *testing.T) {
	// Example from the WS-Security UsernameToken profile 1.0: nonce, created and password give this digest.
	nonce, _ := base64.StdEncoding.DecodeString("LKqI6G/AikKCQrN0zqZFlg==")
	if got := PasswordDigest(nonce, "2010-09-16T07:50:45Z", "userpassword"); got != "tuOSpGlFlIXsozq4HFNeeGeFLEI=" {
		t.Fatalf("digest %s", got)
	}
}

func TestNormaliseCodec(t *testing.T) {
	for in, want := range map[string]string{"H264": "H264", "h.265": "H265", "HEVC": "H265", "JPEG": "MJPEG", " mpeg4 ": "MPEG4"} {
		if got := NormaliseCodec(in); got != want {
			t.Errorf("%q -> %q want %q", in, got, want)
		}
	}
}

func TestRTSPAddressWithBadShapeIsDropped(t *testing.T) {
	for _, raw := range []string{"http://x/y", "rtsp://h:99999/a", "rtsp://h/a b", ""} {
		if _, _, ok := rtspPathAndPort(raw); ok {
			t.Errorf("%q accepted", raw)
		}
	}
	if p, port, ok := rtspPathAndPort("rtsp://10.0.0.5/live?x=1"); !ok || p != "/live?x=1" || port != 554 {
		t.Fatalf("%s %d %v", p, port, ok)
	}
}
