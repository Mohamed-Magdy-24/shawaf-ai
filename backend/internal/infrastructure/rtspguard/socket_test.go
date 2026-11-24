package rtspguard

import (
	"bufio"
	"fmt"
	"io"
	"net"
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
			target += "/track1"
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
