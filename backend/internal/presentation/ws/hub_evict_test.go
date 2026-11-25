package ws

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// A client that never reads must be dropped after MaxClientLag, while a reading client on the
// same site keeps receiving events.
func TestHubEvictsClientStalledLongerThanMaxClientLag(t *testing.T) {
	old := MaxClientLag
	MaxClientLag = 300 * time.Millisecond
	defer func() { MaxClientLag = old }()
	h := NewHub()
	go h.Run()
	srv := httptest.NewServer(http.HandlerFunc(h.HandleWS))
	defer srv.Close()
	dial := func(user string) *websocket.Conn {
		ticket := h.CreateCheckedTicket("site-evict", user, nil, time.Now().Add(time.Minute))
		c, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+"?ticket="+ticket, nil)
		if err != nil {
			t.Fatal(err)
		}
		return c
	}
	stalled := dial("stalled")
	defer stalled.Close()
	healthy := dial("healthy")
	defer healthy.Close()
	got := make(chan struct{}, 100000)
	go func() {
		for {
			if _, _, err := healthy.ReadMessage(); err != nil {
				return
			}
			got <- struct{}{}
		}
	}()
	count := func() int {
		h.mu.Lock()
		defer h.mu.Unlock()
		return len(h.siteClients["site-evict"])
	}
	deadline := time.Now().Add(5 * time.Second)
	for count() != 2 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if count() != 2 {
		t.Fatalf("expected 2 registered clients, got %d", count())
	}
	big := []byte(`{"data":"` + strings.Repeat("x", 64*1024) + `"}`)
	end := time.Now().Add(8 * time.Second)
	for count() == 2 && time.Now().Before(end) {
		h.Broadcast("site-evict", big)
		time.Sleep(5 * time.Millisecond)
	}
	if count() != 1 {
		t.Fatalf("stalled client was not evicted, registered=%d", count())
	}
	for len(got) > 0 {
		<-got
	}
	h.Broadcast("site-evict", []byte(`{"data":"after"}`))
	select {
	case <-got:
	case <-time.After(2 * time.Second):
		t.Fatal("healthy client stopped receiving after the eviction")
	}
}
