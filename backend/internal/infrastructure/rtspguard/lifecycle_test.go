package rtspguard

import (
	"fmt"
	"net"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestLeaseCapacityAndRelease(t *testing.T) {
	g, e := New("127.0.0.1:0", "")
	if e != nil {
		t.Fatal(e)
	}
	defer g.Close()
	leases := []*Lease{}
	for i := 0; i < 256; i++ {
		l, e := g.Lease("rtsp://127.0.0.1:9/live", nil, time.Second)
		if e != nil {
			t.Fatal(e)
		}
		leases = append(leases, l)
	}
	if _, e = g.Lease("rtsp://127.0.0.1:9/live", nil, time.Second); e == nil {
		t.Fatal("unbounded capacity")
	}
	leases[0].Release()
	leases[0].Release()
	if _, e = g.Lease("rtsp://127.0.0.1:9/live", nil, time.Second); e != nil {
		t.Fatal("release did not recover capacity")
	}
}
func TestLeaseTTLAndRevocationCleanup(t *testing.T) {
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	var ok atomic.Bool
	ok.Store(true)
	l, _ := g.Lease("rtsp://127.0.0.1:9/live", ok.Load, 30*time.Second)
	var cleaned atomic.Int32
	l.OnRelease(func() { cleaned.Add(1) })
	ok.Store(false)
	select {
	case <-l.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("revocation retained credential mapping")
	}
	// Done is signalled before the release callback runs, so wait briefly for it.
	deadline := time.Now().Add(3 * time.Second)
	for cleaned.Load() == 0 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	l.Release()
	if cleaned.Load() != 1 {
		t.Fatal("cleanup not exactly once")
	}
	short, _ := g.Lease("rtsp://127.0.0.1:9/live", nil, time.Millisecond)
	select {
	case <-short.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("TTL ignored")
	}
}
func TestDisconnectReleasesMapping(t *testing.T) {
	cam, _ := net.Listen("tcp", "127.0.0.1:0")
	defer cam.Close()
	go func() {
		c, e := cam.Accept()
		if e == nil {
			defer c.Close()
			b := make([]byte, 1000)
			c.Read(b)
		}
	}()
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	g.grace = 2 * time.Second
	l, _ := g.Lease("rtsp://"+cam.Addr().String()+"/live", nil, 30*time.Second)
	c, _ := net.Dial("tcp", g.ln.Addr().String())
	fmt.Fprintf(c, "OPTIONS %s RTSP/1.0\r\nCSeq: 1\r\n\r\n", l.URL)
	c.Close()
	// The mapping survives the grace period so a decoder can reconnect, then it is released.
	select {
	case <-l.Done():
		t.Fatal("mapping released before the reconnect grace ended")
	case <-time.After(1 * time.Second):
	}
	select {
	case <-l.Done():
	case <-time.After(8 * time.Second):
		t.Fatal("disconnect retained mapping past the grace period")
	}
}

func TestDisconnectGraceIsConfigurable(t *testing.T) {
	t.Setenv("RTSP_GUARD_DISCONNECT_GRACE_SECONDS", "7")
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	if g.grace != 7*time.Second {
		t.Fatalf("grace %v", g.grace)
	}
	t.Setenv("RTSP_GUARD_DISCONNECT_GRACE_SECONDS", "0")
	h, _ := New("127.0.0.1:0", "")
	defer h.Close()
	if h.grace != 25*time.Second {
		t.Fatalf("default grace %v", h.grace)
	}
}
func TestOpaqueCapabilityHasNoCameraPathOrQuery(t *testing.T) {
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	l, e := g.Lease("rtsp://user:password@127.0.0.1:9/sensitive/camera?token=secret", nil, time.Second)
	if e != nil {
		t.Fatal(e)
	}
	defer l.Release()
	if strings.Contains(l.URL, "sensitive") || strings.Contains(l.URL, "token") || strings.Contains(l.URL, "secret") || strings.Contains(l.URL, "user") {
		t.Fatal("upstream data in capability")
	}
}
func TestAcceptedConnectionsAreBounded(t *testing.T) {
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	cs := []net.Conn{}
	defer func() {
		for _, c := range cs {
			c.Close()
		}
	}()
	for i := 0; i < 80; i++ {
		c, e := net.Dial("tcp", g.ln.Addr().String())
		if e == nil {
			cs = append(cs, c)
		}
	}
	time.Sleep(100 * time.Millisecond)
	if len(g.slots) > 64 {
		t.Fatal("accepted sockets exceed limit")
	}
}
func TestOpaqueRequestRebuildsWholeUpstreamTarget(t *testing.T) {
	cam, _ := net.Listen("tcp", "127.0.0.1:0")
	defer cam.Close()
	request := make(chan string, 1)
	go func() {
		c, e := cam.Accept()
		if e != nil {
			return
		}
		defer c.Close()
		b := make([]byte, 2048)
		n, _ := c.Read(b)
		request <- string(b[:n])
		c.Write([]byte("RTSP/1.0 200 OK\r\nCSeq: 1\r\n\r\n"))
	}()
	g, _ := New("127.0.0.1:0", "")
	defer g.Close()
	l, e := g.Lease("rtsp://"+cam.Addr().String()+"/sensitive/path?token=secret", nil, time.Second)
	if e != nil {
		t.Fatal(e)
	}
	defer l.Release()
	c, e := net.Dial("tcp", g.ln.Addr().String())
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	fmt.Fprintf(c, "OPTIONS %s RTSP/1.0\r\nCSeq: 1\r\n\r\n", l.URL)
	select {
	case got := <-request:
		if !strings.Contains(got, "/sensitive/path?token=secret RTSP/1.0") {
			t.Fatal("upstream target not reconstructed")
		}
	case <-time.After(time.Second):
		t.Fatal("no upstream request")
	}
}
