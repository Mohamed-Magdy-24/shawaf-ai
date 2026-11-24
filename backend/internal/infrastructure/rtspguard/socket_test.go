package rtspguard

import (
	"bufio"
	"fmt"
	"github.com/bluenviron/gortsplib/v4/pkg/auth"
	"github.com/bluenviron/gortsplib/v4/pkg/base"
	"io"
	"net"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestRedirectCannotReachSecondTarget(t *testing.T) {
	sink, _ := net.Listen("tcp", "127.0.0.1:0")
	defer sink.Close()
	hit := make(chan bool, 1)
	go func() {
		c, e := sink.Accept()
		if e == nil {
			hit <- true
			c.Close()
		}
	}()
	cam, _ := net.Listen("tcp", "127.0.0.1:0")
	defer cam.Close()
	go func() {
		c, e := cam.Accept()
		if e != nil {
			return
		}
		defer c.Close()
		b := make([]byte, 4096)
		c.Read(b)
		fmt.Fprintf(c, "RTSP/1.0 302 Moved\r\nCSeq: 1\r\nLocation: rtsp://%s/private\r\n\r\n", sink.Addr())
	}()
	g, e := New("127.0.0.1:0", "")
	if e != nil {
		t.Fatal(e)
	}
	defer g.Close()
	target, e := g.Register("rtsp://" + cam.Addr().String() + "/live")
	if e != nil {
		t.Fatal(e)
	}
	c, e := net.Dial("tcp", g.ln.Addr().String())
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(time.Second))
	fmt.Fprintf(c, "DESCRIBE %s RTSP/1.0\r\nCSeq: 1\r\n\r\n", target)
	b, _ := io.ReadAll(c)
	if strings.Contains(string(b), "Location") || len(b) > 0 {
		t.Fatal("redirect escaped guard")
	}
	select {
	case <-hit:
		t.Fatal("second target reached")
	default:
	}
}

func TestDescribeSetupPlayNeverDisclosesCameraURL(t *testing.T) {
	cam, e := net.Listen("tcp", "127.0.0.1:0")
	if e != nil {
		t.Fatal(e)
	}
	defer cam.Close()
	remote := "rtsp://" + cam.Addr().String() + "/private-camera"
	secretURL := remote + "?token=synthetic-secret"
	go func() {
		c, e := cam.Accept()
		if e != nil {
			return
		}
		defer c.Close()
		r := bufio.NewReader(c)
		for i := 1; i <= 3; i++ {
			if _, e = readPacket(r); e != nil {
				return
			}
			body := ""
			extra := ""
			switch i {
			case 1:
				body = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=" + secretURL + "\r\ni=" + secretURL + "\r\nu=" + secretURL + "\r\nt=0 0\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:" + remote + "/track1?token=synthetic-secret\r\n"
				extra = "Content-Type: application/sdp\r\nContent-Base: " + secretURL + "\r\n"
			case 2:
				extra = "Session: safe-session;timeout=60\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\nContent-Location: " + secretURL + "\r\n"
			case 3:
				extra = "Session: safe-session\r\nRTP-Info: url=" + secretURL + ";seq=1;rtptime=1\r\nX-Camera-URL: rtsp://user:synthetic-secret@" + cam.Addr().String() + "/private-camera\r\n"
			}
			fmt.Fprintf(c, "RTSP/1.0 200 OK\r\nCSeq: %d\r\n%sContent-Length: %d\r\n\r\n%s", i, extra, len(body), body)
		}
	}()
	g, e := New("127.0.0.1:0", "")
	if e != nil {
		t.Fatal(e)
	}
	defer g.Close()
	l, e := g.Lease(secretURL, nil, 10*time.Second)
	if e != nil {
		t.Fatal(e)
	}
	defer l.Release()
	down, e := net.Dial("tcp", g.ln.Addr().String())
	if e != nil {
		t.Fatal(e)
	}
	defer down.Close()
	down.SetDeadline(time.Now().Add(3 * time.Second))
	r := bufio.NewReader(down)
	for i, method := range []string{"DESCRIBE", "SETUP", "PLAY"} {
		extra := ""
		target := l.URL
		if method == "SETUP" {
			extra = "Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n"
			target += "/track0"
		}
		fmt.Fprintf(down, "%s %s RTSP/1.0\r\nCSeq: %d\r\n%s\r\n", method, target, i+1, extra)
		packet, e := readPacket(r)
		if e != nil {
			t.Fatal(method, e)
		}
		for _, bad := range []string{"synthetic-secret", "private-camera", "user:"} {
			if strings.Contains(string(packet), bad) {
				t.Fatal(method, "disclosed upstream target")
			}
		}
		if !strings.HasPrefix(string(packet), "RTSP/1.0 200") {
			t.Fatal("protocol exchange failed")
		}
	}
}

// The query suffix is a real Dahua SDP control shape: the track is part of
// the query, not a path suffix. Assert exact upstream SETUP, not just a 200.
func TestDahuaDigestDescribeSetupPlay(t *testing.T) {
	cam, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer cam.Close()
	remote := "rtsp://" + cam.Addr().String() + "/cam/realmonitor?channel=1&subtype=0"
	control := remote + "&unicast=true/trackID=0"
	outcome := make(chan error, 1)
	go func() {
		outcome <- func() error {
			c, err := cam.Accept()
			if err != nil {
				return err
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(4 * time.Second))
			r := bufio.NewReader(c)
			var req base.Request
			first, err := readPacket(r)
			if err != nil {
				return err
			}
			if err = req.Unmarshal(bufio.NewReader(strings.NewReader(string(first)))); err != nil {
				return err
			}
			if req.URL.String() != remote || len(req.Header["Authorization"]) != 0 || strings.Contains(string(first), "synthetic-password") {
				return fmt.Errorf("first request not clean")
			}
			nonce := "synthetic-nonce"
			challenge := auth.GenerateWWWAuthenticate([]auth.VerifyMethod{auth.VerifyMethodDigestMD5}, "Dahua", nonce)
			fmt.Fprintf(c, "RTSP/1.0 401 Unauthorized\r\nCSeq: 1\r\nWWW-Authenticate: %s\r\n\r\n", challenge[0])
			for i, method := range []string{"DESCRIBE", "SETUP", "PLAY"} {
				packet, err := readPacket(r)
				if err != nil {
					return err
				}
				req = base.Request{}
				if err = req.Unmarshal(bufio.NewReader(strings.NewReader(string(packet)))); err != nil {
					return err
				}
				expected := remote
				if method == "SETUP" {
					expected = control
				}
				if string(req.Method) != method || req.URL.String() != expected || req.URL.User != nil {
					return fmt.Errorf("incorrect clean %s target", method)
				}
				if err = auth.Verify(&req, "synthetic-user", "synthetic-password", []auth.VerifyMethod{auth.VerifyMethodDigestMD5}, "Dahua", nonce); err != nil {
					return fmt.Errorf("%s digest: %w", method, err)
				}
				body, extra := "", ""
				if method == "DESCRIBE" {
					body = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=Dahua\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\na=control:*\r\nm=video 0 RTP/AVP 96\r\na=rtpmap:96 H264/90000\r\na=control:" + control + "\r\n"
					extra = "Content-Type: application/sdp; charset=utf-8\r\nContent-Base: " + remote + "\r\n"
				} else {
					extra = "Session: session123\r\nTransport: RTP/AVP;unicast;interleaved=0;mode=\"play\";source=127.0.0.1;x-dahua=synthetic-secret;vendor-flag\r\n"
				}
				fmt.Fprintf(c, "RTSP/1.0 200 OK\r\nCSeq: %d\r\n%sContent-Length: %d\r\n\r\n%s", i+1, extra, len(body), body)
			}
			return nil
		}()
	}()
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	u, _ := url.Parse(remote)
	u.User = url.UserPassword("synthetic-user", "synthetic-password")
	l, err := g.Lease(u.String(), nil, 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Release()
	down, err := net.Dial("tcp", g.ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer down.Close()
	down.SetDeadline(time.Now().Add(5 * time.Second))
	r := bufio.NewReader(down)
	track := ""
	for i, method := range []string{"DESCRIBE", "SETUP", "PLAY"} {
		target, extra := l.URL, ""
		if method == "SETUP" {
			target = track
			extra = "Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n"
		}
		fmt.Fprintf(down, "%s %s RTSP/1.0\r\nCSeq: %d\r\n%s\r\n", method, target, i+1, extra)
		packet, err := readPacket(r)
		if err != nil {
			select {
			case serverErr := <-outcome:
				t.Fatalf("%s: %v; camera: %v", method, err, serverErr)
			default:
				t.Fatal(method, err)
			}
		}
		if !strings.HasPrefix(string(packet), "RTSP/1.0 200") {
			t.Fatal(method, "failed")
		}
		for _, bad := range []string{"realmonitor", "channel=", "subtype=", "127.0.0.1", "synthetic-user", "synthetic-password", "source="} {
			// The relay itself is loopback. Check body/Transport rather than opaque base.
			check := strings.ReplaceAll(string(packet), l.URL, "rtsp://relay/opaque")
			if strings.Contains(check, bad) {
				t.Fatal(method, "disclosure", bad)
			}
		}
		if method == "DESCRIBE" {
			for _, line := range strings.Split(string(packet), "\r\n") {
				if strings.HasPrefix(line, "a=control:"+l.URL+"/") {
					track = strings.TrimPrefix(line, "a=control:")
				}
			}
			if track == "" {
				t.Fatal("track missing")
			}
		}
	}
	if err := <-outcome; err != nil {
		t.Fatal(err)
	}
}

func TestDownstreamTraversalDoesNotReachCamera(t *testing.T) {
	for _, suffix := range []string{"/../config", "/%2e%2e/config", "/%252e%252e/config", "/unknown"} {
		t.Run(suffix, func(t *testing.T) {
			cam, _ := net.Listen("tcp", "127.0.0.1:0")
			defer cam.Close()
			received := make(chan int, 1)
			go func() {
				c, err := cam.Accept()
				if err != nil {
					return
				}
				defer c.Close()
				c.SetReadDeadline(time.Now().Add(time.Second))
				b := make([]byte, 4096)
				n, _ := c.Read(b)
				received <- n
			}()
			g, _ := New("127.0.0.1:0", "")
			defer g.Close()
			l, err := g.Lease("rtsp://"+cam.Addr().String()+"/live", nil, time.Second)
			if err != nil {
				t.Fatal(err)
			}
			defer l.Release()
			down, err := net.Dial("tcp", g.ln.Addr().String())
			if err != nil {
				t.Fatal(err)
			}
			defer down.Close()
			down.SetDeadline(time.Now().Add(2 * time.Second))
			fmt.Fprintf(down, "SETUP %s%s RTSP/1.0\r\nCSeq: 1\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n", l.URL, suffix)
			b, _ := io.ReadAll(down)
			if len(b) != 0 {
				t.Fatal("unsafe request accepted")
			}
			select {
			case n := <-received:
				if n != 0 {
					t.Fatal("unsafe path sent to camera")
				}
			case <-time.After(2 * time.Second):
				t.Fatal("upstream did not close")
			}
		})
	}
}

// Realistic Dahua IPC exchange: Content-Base is the query URL plus "/", the track
// control is the relative "trackID=0", the SDP carries Dahua attributes, and the
// camera only accepts SETUP on base+"/trackID=0" (query kept before the track).
func TestDahuaRelativeTrackKeepsQueryForm(t *testing.T) {
	cam, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer cam.Close()
	remote := "rtsp://" + cam.Addr().String() + "/cam/realmonitor?channel=1&subtype=0"
	outcome := make(chan error, 1)
	go func() {
		outcome <- func() error {
			c, err := cam.Accept()
			if err != nil {
				return err
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(4 * time.Second))
			r := bufio.NewReader(c)
			nonce := "synthetic-nonce"
			authed := false
			for i := 0; i < 5; i++ {
				packet, err := readPacket(r)
				if err != nil {
					return err
				}
				var req base.Request
				if err = req.Unmarshal(bufio.NewReader(strings.NewReader(string(packet)))); err != nil {
					return err
				}
				if !authed {
					challenge := auth.GenerateWWWAuthenticate([]auth.VerifyMethod{auth.VerifyMethodDigestMD5}, "Login to 4K", nonce)
					fmt.Fprintf(c, "RTSP/1.0 401 Unauthorized\r\nCSeq: 1\r\nWWW-Authenticate: %s\r\n\r\n", challenge[0])
					authed = true
					continue
				}
				switch string(req.Method) {
				case "DESCRIBE":
					body := "v=0\r\no=- 2251938 2251938 IN IP4 0.0.0.0\r\ns=Media Server\r\nc=IN IP4 0.0.0.0\r\nt=0 0\r\na=control:*\r\na=packetization-supported:DH\r\na=rtppayload-supported:DH\r\na=range:npt=now-\r\nm=video 0 RTP/AVP 96\r\na=control:trackID=0\r\na=framerate:25.000000\r\na=rtpmap:96 H264/90000\r\na=fmtp:96 packetization-mode=1;profile-level-id=64001F;sprop-parameter-sets=Z2QAH6zZQFAFuhAAAAMAEAAAAwMo8YMZYA==,aOvssiw=\r\na=recvonly\r\n"
					fmt.Fprintf(c, "RTSP/1.0 200 OK\r\nCSeq: 2\r\nServer: Rtsp Server/3.0\r\nContent-Type: application/sdp\r\nContent-Base: %s/\r\nContent-Length: %d\r\n\r\n%s", remote, len(body), body)
				case "SETUP":
					if req.URL.String() != remote+"/trackID=0" {
						fmt.Fprintf(c, "RTSP/1.0 404 Not Found\r\nCSeq: 3\r\n\r\n")
						return fmt.Errorf("camera saw SETUP target in wrong form")
					}
					fmt.Fprintf(c, "RTSP/1.0 200 OK\r\nCSeq: 3\r\nSession: 3D3D4AB1;timeout=60\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1;ssrc=6A0F3C12\r\n\r\n")
				case "PLAY":
					fmt.Fprintf(c, "RTSP/1.0 200 OK\r\nCSeq: 4\r\nSession: 3D3D4AB1\r\nRange: npt=0.000000-\r\nRTP-Info: url=trackID=0;seq=1;rtptime=0\r\n\r\n$\x00\x00\x04abcd")
					return nil
				}
			}
			return nil
		}()
	}()
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	u, _ := url.Parse(remote)
	u.User = url.UserPassword("synthetic-user", "synthetic-password")
	l, err := g.Lease(u.String(), nil, 10*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Release()
	down, err := net.Dial("tcp", g.ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer down.Close()
	down.SetDeadline(time.Now().Add(5 * time.Second))
	r := bufio.NewReader(down)
	track := ""
	for i, method := range []string{"DESCRIBE", "SETUP", "PLAY"} {
		target, extra := l.URL, ""
		if method == "SETUP" {
			target = track
			extra = "Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n"
		}
		fmt.Fprintf(down, "%s %s RTSP/1.0\r\nCSeq: %d\r\n%s\r\n", method, target, i+1, extra)
		packet, err := readPacket(r)
		if err != nil || !strings.HasPrefix(string(packet), "RTSP/1.0 200") {
			t.Fatalf("%s failed: %v %q", method, err, packet)
		}
		if method == "DESCRIBE" {
			for _, line := range strings.Split(string(packet), "\r\n") {
				if strings.HasPrefix(line, "a=control:"+l.URL+"/") {
					track = strings.TrimPrefix(line, "a=control:")
				}
				if strings.Contains(line, "packetization-supported") || strings.Contains(line, "realmonitor") {
					t.Fatal("unsafe or vendor line forwarded", line)
				}
			}
			if track == "" {
				t.Fatal("track missing")
			}
		}
	}
	// Interleaved media right after the PLAY reply must flow.
	media, err := readPacket(r)
	if err != nil || len(media) == 0 || media[0] != '$' {
		t.Fatalf("interleaved media not relayed: %v", err)
	}
	if err := <-outcome; err != nil {
		t.Fatal(err)
	}
}

func TestTeardownErrorsAreNotFaults(t *testing.T) {
	if !isTeardown(net.ErrClosed) {
		t.Fatal("closed connection must be quiet")
	}
	if rejectionCode(io.ErrUnexpectedEOF) != "packet_truncated" {
		t.Fatal("truncation must name its step")
	}
}
