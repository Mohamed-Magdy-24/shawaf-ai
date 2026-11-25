package crypto

import (
	"errors"
	"sync"
	"testing"
)

// With every slot taken, a password check must give up with ErrBusy instead of allocating more memory.
func TestVerifyPasswordRefusesWhenSlotsAreFull(t *testing.T) {
	h, err := HashPassword("pw")
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < maxConcurrentHashes; i++ {
		hashGate <- struct{}{}
	}
	_, err = VerifyPassword("pw", h)
	for i := 0; i < maxConcurrentHashes; i++ {
		<-hashGate
	}
	if !errors.Is(err, ErrBusy) {
		t.Fatalf("expected ErrBusy, got %v", err)
	}
	if ok, err := VerifyPassword("pw", h); err != nil || !ok {
		t.Fatalf("recovered check failed: %v %v", ok, err)
	}
}

func TestConcurrentChecksNeverExceedGate(t *testing.T) {
	h, _ := HashPassword("pw")
	var wg sync.WaitGroup
	for i := 0; i < 12; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); _, _ = VerifyPassword("pw", h) }()
	}
	wg.Wait()
	if len(hashGate) != 0 {
		t.Fatalf("slots leaked: %d", len(hashGate))
	}
}
