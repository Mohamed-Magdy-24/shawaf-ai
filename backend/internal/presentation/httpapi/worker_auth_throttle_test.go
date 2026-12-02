package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestWorkerTokenGuessingIsThrottledAndLocksOutTheGuesser(t *testing.T) {
	workerAuthFailures = newStrictRateLimiterFloat(0.0001, 5) // tiny refill: no wall-clock waiting in the test
	s := &Server{sharedToken: "0123456789abcdef0123456789abcdef"}
	h := s.workerAuthMiddleware(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) })
	call := func(ip, token string) int {
		r := httptest.NewRequest(http.MethodPost, "/api/v1/edge/events", nil)
		r.RemoteAddr = ip + ":1234"
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		h(w, r)
		return w.Code
	}
	if got := call("10.0.0.9", "0123456789abcdef0123456789abcdef"); got != 200 {
		t.Fatalf("right token must pass, got %d", got)
	}
	var codes []int
	for i := 0; i < 12; i++ {
		codes = append(codes, call("10.0.0.5", "wrong-guess"))
	}
	if codes[0] != 401 || codes[len(codes)-1] != 429 {
		t.Fatalf("expected 401s then 429, got %v", codes)
	}
	if got := call("10.0.0.5", "0123456789abcdef0123456789abcdef"); got != 429 {
		t.Fatalf("a locked address must stay locked even with the right token, got %d", got)
	}
	if got := call("10.0.0.9", "0123456789abcdef0123456789abcdef"); got != 200 {
		t.Fatalf("another address (the real worker) must be unaffected, got %d", got)
	}
}
