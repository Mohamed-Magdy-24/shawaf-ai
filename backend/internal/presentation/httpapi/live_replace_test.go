package httpapi

import "testing"

func TestReplaceOldestKeepsOneBeforeNewSession(t *testing.T) {
	l := &sessionLimits{users: map[string]int{}, cameras: map[string]int{}, ends: map[string][]*liveEnd{}}
	ended := 0
	for i := 0; i < 2; i++ {
		l.track("u", "c", func() { ended++ })
	}
	l.replaceOldest("u", "c")
	if ended != 2-maxLiveSessionsPerUserCamera+1 {
		t.Fatalf("ended %d", ended)
	}
	l.replaceOldest("other", "c")
	if ended != 1 {
		t.Fatal("another user's sessions must not end")
	}
}
