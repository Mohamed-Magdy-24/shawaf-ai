package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestPerUserRateLimitBoundsOneAccount(t *testing.T) {
	claims := &UserClaims{UserID: "protections-test-user"}
	srv := &Server{}
	allowed := 0
	for i := 0; i < 1000; i++ {
		rec := httptest.NewRecorder()
		if srv.allowPerUserRequest(rec, claims) {
			allowed++
		} else if rec.Code != http.StatusTooManyRequests {
			t.Fatalf("refusal status = %d, want 429", rec.Code)
		}
	}
	if allowed == 0 || allowed >= 1000 {
		t.Fatalf("allowed %d/1000, want burst-limited", allowed)
	}
	// A different account is unaffected by the first one's exhaustion.
	rec := httptest.NewRecorder()
	if !srv.allowPerUserRequest(rec, &UserClaims{UserID: "protections-test-other"}) {
		t.Fatal("second account refused by first account's limit")
	}
}

func TestIdempotencyReplaysRepeatAndSkips5xx(t *testing.T) {
	claims := &UserClaims{UserID: "protections-test-idem"}
	calls := 0
	handler := func(w http.ResponseWriter, r *http.Request) {
		calls++
		w.WriteHeader(http.StatusCreated)
		_, _ = w.Write([]byte(`{"id":"one"}`))
	}
	for i := 0; i < 2; i++ {
		req := httptest.NewRequest(http.MethodPost, "/api/v1/cameras", nil)
		req.Header.Set("Idempotency-Key", "key-1")
		serveIdempotent(httptest.NewRecorder(), req, claims, handler)
	}
	if calls != 1 {
		t.Fatalf("handler ran %d times, want 1 (replay)", calls)
	}
	// No header: always runs.
	req := httptest.NewRequest(http.MethodPost, "/api/v1/cameras", nil)
	serveIdempotent(httptest.NewRecorder(), req, claims, handler)
	if calls != 2 {
		t.Fatalf("handler ran %d times, want 2 without header", calls)
	}
	// 5xx is never replayed.
	fails := 0
	failHandler := func(w http.ResponseWriter, r *http.Request) {
		fails++
		w.WriteHeader(http.StatusInternalServerError)
	}
	for i := 0; i < 2; i++ {
		req := httptest.NewRequest(http.MethodPost, "/api/v1/persons", nil)
		req.Header.Set("Idempotency-Key", "key-2")
		serveIdempotent(httptest.NewRecorder(), req, claims, failHandler)
	}
	if fails != 2 {
		t.Fatalf("5xx handler ran %d times, want 2 (no replay)", fails)
	}
}

func TestIdempotencyDoesNotReplayTruncatedBody(t *testing.T) {
	claims := &UserClaims{UserID: "protections-test-big"}
	calls := 0
	big := make([]byte, idempotencyMaxBody+1)
	handler := func(w http.ResponseWriter, r *http.Request) {
		calls++
		_, _ = w.Write(big)
	}
	for i := 0; i < 2; i++ {
		req := httptest.NewRequest(http.MethodPost, "/api/v1/reports", nil)
		req.Header.Set("Idempotency-Key", "key-big")
		serveIdempotent(httptest.NewRecorder(), req, claims, handler)
	}
	if calls != 2 {
		t.Fatalf("handler ran %d times, want 2 (oversized body must not replay truncated)", calls)
	}
}
