package httpapi

import (
	"net/http"
	"sync"
)

// Per-user rate limit, layered under the per-IP anti-DoS limiter
// (RateLimiterMiddleware, 5000/s) and the login lockout. The IP limiter cannot
// see a single compromised or runaway operator account behind a shared NAT or
// the loopback-served console; this bounds one account's request rate wherever
// it connects from. 20/s sustained, burst 300: far above console polling,
// far below scraping or credential-stuffing throughput.
// One limiter per Server instance: production runs one Server, while tests
// build many and must not share a bucket across cases.
var perUserLimiters sync.Map // map[*Server]*RateLimiter

func (s *Server) perUserLimiter() *RateLimiter {
	limiter, _ := perUserLimiters.LoadOrStore(s, NewRateLimiter(20, 300))
	return limiter.(*RateLimiter)
}

// allowPerUserRequest is called from authMiddleware once claims are validated
// (integration: one check immediately before next.ServeHTTP). It answers 429
// itself and reports whether the request may proceed.
func (s *Server) allowPerUserRequest(w http.ResponseWriter, claims *UserClaims) bool {
	if claims == nil || claims.UserID == "" {
		return true // unauthenticated paths never reach here; auth already refused them
	}
	if !s.perUserLimiter().allow("user:" + claims.UserID) {
		w.Header().Set("Retry-After", "1")
		http.Error(w, `{"error":"too many requests"}`, http.StatusTooManyRequests)
		return false
	}
	return true
}
