package ws

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// Fan-out under load: many connected clients on one site, some that never read, and a burst of events.
// The hub must keep delivering to healthy clients, evict the stalled ones, and never block the producer.
func TestHubFanOutAndBackpressureUnderBurst(t *testing.T) {
	const fast, stalled, burst = 300, 20, 600
	h := NewHub()
	go h.Run()
	srv := httptest.NewServer(http.HandlerFunc(h.HandleWS))
	defer srv.Close()
	dial := func(user string) *websocket.Conn {
		ticket := h.CreateCheckedTicket("site-load", user, nil, time.Now().Add(time.Minute))
		c, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+"?ticket="+ticket, nil)
		if err != nil {
			t.Fatalf("dial %s: %v", user, err)
		}
		return c
	}
	var received int64
	var wg sync.WaitGroup
	conns := []*websocket.Conn{}
	for i := 0; i < fast; i++ {
		c := dial("fast-" + string(rune('a'+i%26)) + string(rune('a'+i/26)))
		conns = append(conns, c)
		wg.Add(1)
		go func(c *websocket.Conn) {
			defer wg.Done()
			for {
				c.SetReadDeadline(time.Now().Add(3 * time.Second))
				_, data, err := c.ReadMessage()
				if err != nil {
					return
				}
				if strings.Contains(string(data), "\n") {
					t.Error("several JSON documents were batched into one frame")
				}
				atomic.AddInt64(&received, 1)
			}
		}(c)
	}
	for i := 0; i < stalled; i++ {
		conns = append(conns, dial("stalled-"+string(rune('a'+i))))
	}
	defer func() {
		for _, c := range conns {
			c.Close()
		}
	}()
	waitCount := func(want int) int {
		for i := 0; i < 100; i++ {
			h.mu.RLock()
			n := len(h.siteClients["site-load"])
			h.mu.RUnlock()
			if n >= want {
				return n
			}
			time.Sleep(50 * time.Millisecond)
		}
		h.mu.RLock()
		defer h.mu.RUnlock()
		return len(h.siteClients["site-load"])
	}
	if n := waitCount(fast + stalled); n < fast+stalled {
		t.Fatalf("only %d of %d clients registered", n, fast+stalled)
	}
	payload := []byte(`{"type":"violation","pad":"` + strings.Repeat("x", 2048) + `"}`)
	start := time.Now()
	for i := 0; i < burst; i++ {
		h.Broadcast("site-load", payload)
	}
	produce := time.Since(start)
	time.Sleep(3500 * time.Millisecond)
	wg.Wait()
	h.mu.RLock()
	left := len(h.siteClients["site-load"])
	h.mu.RUnlock()
	got := atomic.LoadInt64(&received)
	t.Logf("%d fast + %d stalled clients, burst of %d x %d bytes: producer finished in %v, fast clients received %d of %d (%.1f%%), clients still registered %d (stalled ones are evicted after MaxClientLag)",
		fast, stalled, burst, len(payload), produce, got, int64(fast)*burst, 100*float64(got)/float64(int64(fast)*burst), left)
	if produce > 5*time.Second {
		t.Errorf("the producer was blocked for %v by slow consumers", produce)
	}
	if left < fast {
		t.Errorf("healthy clients were evicted by a burst: only %d of %d remain", left, fast)
	}
	if got == 0 {
		t.Error("no healthy client received anything")
	}
}
