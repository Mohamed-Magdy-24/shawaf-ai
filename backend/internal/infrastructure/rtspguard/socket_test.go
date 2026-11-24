package rtspguard

import (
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
