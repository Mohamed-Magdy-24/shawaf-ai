package ws

import (
	"testing"
	"time"
)

// With nobody draining the fan-out queue, BroadcastEvent must return at once and count the drops
// instead of blocking the ingest request behind it.
func TestBroadcastEventNeverBlocksWhenTheQueueIsFull(t *testing.T) {
	h := NewHub() // run loop not started: the queue only fills
	done := make(chan struct{})
	go func() {
		for i := 0; i < cap(h.broadcastCh)+50; i++ {
			_ = h.BroadcastEvent("site", map[string]string{"n": "x"})
		}
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("BroadcastEvent blocked on a full queue")
	}
	if got := h.DroppedBroadcasts(); got != 50 {
		t.Fatalf("expected 50 dropped alerts, got %d", got)
	}
}
