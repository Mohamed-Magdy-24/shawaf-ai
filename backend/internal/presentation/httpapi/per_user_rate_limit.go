package httpapi

import "net/http"

// Per-user rate limit, layered under the per-IP anti-DoS limiter
// (RateLimiterMiddleware, 5000/s) and the login lockout. The IP limiter cannot
// see a single compromised or runaway operator account behind a shared NAT or
// the loopback-served console; this bounds one account's request rate wherever
// it connects from. 20/s sustained, burst 60: far above console polling,
// far below scraping or credential-stuffing throughput.
var perUserLimiter = NewRateLimiter(20, 60)

// allowPerUserRequest is called from authMiddleware once claims are validated
// (integration: one check immediately before next.ServeHTTP). It answers 429
// itself and reports whether the request may proceed.
func allowPerUserRequest(w http.ResponseWriter, claims *UserClaims) bool {
	if claims == nil || claims.UserID == "" {
		return true // unauthenticated paths never reach here; auth already refused them
	}
	if !perUserLimiter.allow("user:" + claims.UserID) {
		w.Header().Set("Retry-After", "1")
		http.Error(w, `{"error":"too many requests"}`, http.StatusTooManyRequests)
		return false
	}
	return true
}
