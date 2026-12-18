package httpapi

import (
	"bufio"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/binary"
	"fmt"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/presentation/ws"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/config"
)

// SecurityHeadersMiddleware adds mandatory production security headers to all HTTP responses
func (s *Server) SecurityHeadersMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("X-XSS-Protection", "1; mode=block")
		w.Header().Set("Strict-Transport-Security", "max-age=31536000; includeSubDomains")
		w.Header().Set("Content-Security-Policy", "default-src 'self'")
		w.Header().Set("Referrer-Policy", "no-referrer")
		if strings.HasPrefix(r.URL.Path, "/api/") {
			// API answers carry personal data; handlers that serve files set their own value.
			w.Header().Set("Cache-Control", "no-store")
		}
		next.ServeHTTP(w, r)
	})
}

// Limiter sizing. The table is split into shards so one lock never covers every client, each shard holds a
// fixed number of clients, and a new client costs at most evictionProbe map reads, whatever the table holds.
const (
	limiterShards      = 16
	shardCapacity      = 256
	maxTrackedVisitors = limiterShards * shardCapacity
	evictionProbe      = 8
)

// RateLimiter is a concurrent-safe, bounded token bucket limiter keyed by client address.
type RateLimiter struct {
	// key is random per process and secret to it, so a client cannot choose the shard its address lands in.
	key    [32]byte
	shards [limiterShards]limiterShard
	rate   float64 // tokens added per second
	burst  int
	// strict refuses a new client whose shard is full of throttled clients. A non-strict limiter serves it
	// from the shared untracked bucket instead. Lockout limiters are strict: a refused client stays refused.
	strict bool
}

type limiterShard struct {
	mu       sync.Mutex
	visitors map[string]*visitor
	// untracked is one shared bucket for clients that find the shard full of throttled entries (non-strict
	// limiters only). It keeps new clients served without evicting anyone who is locked out.
	untracked visitor
}

type visitor struct {
	tokens    float64
	lastCheck time.Time
}

// NewRateLimiter creates a new RateLimiter instance
func NewRateLimiter(rate, burst int) *RateLimiter {
	return newRateLimiterFloat(float64(rate), burst)
}

func newRateLimiterFloat(ratePerSecond float64, burst int) *RateLimiter {
	rl := &RateLimiter{rate: ratePerSecond, burst: burst}
	if _, err := rand.Read(rl.key[:]); err != nil {
		panic("rate limiter: no randomness for the shard key: " + err.Error())
	}
	for i := range rl.shards {
		rl.shards[i].visitors = make(map[string]*visitor)
		rl.shards[i].untracked = visitor{tokens: float64(burst), lastCheck: time.Now()}
	}
	return rl
}

// newStrictRateLimiterFloat is newRateLimiterFloat for lockouts: when the table cannot take a new client,
// that client is refused instead of sharing a bucket with others.
func newStrictRateLimiterFloat(ratePerSecond float64, burst int) *RateLimiter {
	rl := newRateLimiterFloat(ratePerSecond, burst)
	rl.strict = true
	return rl
}

// limiterKey groups an IPv6 client by its /64, the smallest block one subscriber normally owns, so a
// single host cannot mint billions of addresses to dodge the limit or fill the table.
func limiterKey(ip string) string {
	if p := net.ParseIP(ip); p != nil && p.To4() == nil {
		return p.Mask(net.CIDRMask(64, 128)).String() + "/64"
	}
	return ip
}

// shardIndex places a key with a keyed hash. An unkeyed hash would let an attacker pick addresses that
// all land in one shard and fill it with throttled entries.
func (rl *RateLimiter) shardIndex(key string) int {
	mac := hmac.New(sha256.New, rl.key[:])
	mac.Write([]byte(key))
	return int(binary.BigEndian.Uint64(mac.Sum(nil)[:8]) % limiterShards)
}

func (rl *RateLimiter) shardFor(key string) *limiterShard {
	return &rl.shards[rl.shardIndex(key)]
}

// refill brings v up to date and reports whether it can pay one token now (without paying).
func (rl *RateLimiter) refill(v *visitor, now time.Time) bool {
	v.tokens += now.Sub(v.lastCheck).Seconds() * rl.rate
	v.lastCheck = now
	if v.tokens > float64(rl.burst) {
		v.tokens = float64(rl.burst)
	}
	return v.tokens >= 1.0
}

// makeRoomLocked frees one slot in a full shard by looking at no more than evictionProbe entries. A throttled
// entry is never evicted, so flooding fake addresses cannot reset a lockout. It reports false when every
// probed entry is throttled.
func (rl *RateLimiter) makeRoomLocked(sh *limiterShard, now time.Time) bool {
	victim, seen := "", 0
	var victimIdle time.Duration = -1
	for k, v := range sh.visitors {
		if seen++; seen > evictionProbe {
			break
		}
		if v.tokens+now.Sub(v.lastCheck).Seconds()*rl.rate < 1.0 {
			continue
		}
		if idle := now.Sub(v.lastCheck); idle > victimIdle {
			victim, victimIdle = k, idle
		}
	}
	if victimIdle < 0 {
		return false
	}
	delete(sh.visitors, victim)
	return true
}

func (rl *RateLimiter) allow(ip string) bool {
	key := limiterKey(ip)
	sh := rl.shardFor(key)
	sh.mu.Lock()
	defer sh.mu.Unlock()
	now := time.Now()

	v, exists := sh.visitors[key]
	if !exists {
		if len(sh.visitors) >= shardCapacity && !rl.makeRoomLocked(sh, now) {
			if rl.strict || !rl.refill(&sh.untracked, now) {
				return false
			}
			sh.untracked.tokens--
			return true
		}
		sh.visitors[key] = &visitor{tokens: float64(rl.burst - 1), lastCheck: now}
		return true
	}
	if rl.refill(v, now) {
		v.tokens--
		return true
	}
	return false
}

// exhausted reports whether ip has no tokens left, without spending one.
func (rl *RateLimiter) exhausted(ip string) bool {
	key := limiterKey(ip)
	sh := rl.shardFor(key)
	sh.mu.Lock()
	defer sh.mu.Unlock()
	v, ok := sh.visitors[key]
	if !ok {
		return false
	}
	return v.tokens+time.Since(v.lastCheck).Seconds()*rl.rate < 1.0
}

func (rl *RateLimiter) tracked() int {
	n := 0
	for i := range rl.shards {
		rl.shards[i].mu.Lock()
		n += len(rl.shards[i].visitors)
		rl.shards[i].mu.Unlock()
	}
	return n
}

// workerAuthFailures throttles wrong service tokens per client address: a burst of 20, then one more every 3 s.
// A locked address gets 429 even for a correct token, so guessing cannot outrun the limit.
var workerAuthFailures = newStrictRateLimiterFloat(1.0/3.0, 20)

// rejectWorkerToken answers a wrong service token. The attempt is counted first. If the address cannot be
// counted, the request is refused with 429 rather than 401, so guessing never gets an unthrottled answer.
func rejectWorkerToken(w http.ResponseWriter, clientIP, body string) {
	if !workerAuthFailures.allow(clientIP) {
		http.Error(w, `{"error":"too many failed attempts"}`, http.StatusTooManyRequests)
		return
	}
	http.Error(w, body, http.StatusUnauthorized)
}

// RateLimiterMiddleware bounds request rates per client IP for anti-DoS protection
func (s *Server) RateLimiterMiddleware(next http.Handler) http.Handler {
	limiter := NewRateLimiter(5000, 10000)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ip := getClientIP(r)
		if !limiter.allow(ip) {
			http.Error(w, `{"error":"too many requests"}`, http.StatusTooManyRequests)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// isAllowedOrigin validates the browser Origin. Loopback origins are always allowed
// (the operator app served from the same machine). Any other origin, such as the company
// server address, must be listed by the admin in EDGED_ALLOWED_ORIGINS (comma separated,
// exact scheme://host[:port]).
func isAllowedOrigin(origin string) bool {
	if origin == "" {
		return false
	}
	u, e := url.Parse(origin)
	if e != nil || u.User != nil || u.Path != "" || u.RawQuery != "" || u.Fragment != "" || u.Host == "" {
		return false
	}
	if (u.Scheme == "http" || u.Scheme == "https") && (u.Hostname() == "localhost" || u.Hostname() == "127.0.0.1") {
		return true
	}
	for _, allowed := range strings.Split(os.Getenv("EDGED_ALLOWED_ORIGINS"), ",") {
		if allowed = strings.TrimSpace(allowed); allowed != "" && strings.EqualFold(allowed, origin) {
			return true
		}
	}
	return false
}

// CORSMiddleware enables secure browser access from Flutter web client
func (s *Server) CORSMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		if isAllowedOrigin(origin) {
			w.Header().Set("Access-Control-Allow-Origin", origin)
			w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
			w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept, X-Requested-With, Origin")
			w.Header().Set("Access-Control-Allow-Credentials", "true")
			w.Header().Set("Access-Control-Expose-Headers", "X-Response-Time-Ms")
		}
		w.Header().Add("Vary", "Origin")

		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}

		next.ServeHTTP(w, r)
	})
}

// workerTokenEnvKeys are the environment variables that may carry the global
// edge service token.
var workerTokenEnvKeys = []string{"EDGE_SERVICE_TOKEN", "EDGED_WORKER_SHARED_TOKEN", "WORKER_TOKEN", "SHARED_SECRET_TOKEN"}

// workerSiteTokenPrefix marks a per-site edge token variable:
// EDGE_SITE_TOKEN_<site uuid with hyphens replaced by underscores>. A worker
// at one plant holds only its own site's token, so extracting the secret
// from one edge box no longer hands over write access to every site's
// ingestion endpoints. Deployments that keep a single global token are
// unaffected: the global token stays unbound.
const workerSiteTokenPrefix = "EDGE_SITE_TOKEN_"

// matchWorkerToken compares a presented bearer value against every accepted
// edge service token in constant time. It returns the site the token is
// bound to ("" for the global shared token) and whether anything matched.
func (s *Server) matchWorkerToken(tokenStr string) (boundSite string, ok bool) {
	if s.sharedToken != "" && subtle.ConstantTimeCompare([]byte(tokenStr), []byte(s.sharedToken)) == 1 {
		return "", true
	}
	for _, envKey := range workerTokenEnvKeys {
		if envVal := os.Getenv(envKey); envVal != "" && subtle.ConstantTimeCompare([]byte(tokenStr), []byte(envVal)) == 1 {
			return "", true
		}
	}
	for _, kv := range os.Environ() {
		key, envVal, found := strings.Cut(kv, "=")
		if !found || envVal == "" || !strings.HasPrefix(key, workerSiteTokenPrefix) {
			continue
		}
		parsed, err := uuid.Parse(strings.ReplaceAll(strings.TrimPrefix(key, workerSiteTokenPrefix), "_", "-"))
		if err != nil {
			continue
		}
		if subtle.ConstantTimeCompare([]byte(tokenStr), []byte(envVal)) == 1 {
			return parsed.String(), true
		}
	}
	return "", false
}

// workerSiteScope returns the site a per-site worker token binds this
// request to. The second result is false when the global token was
// presented; the global token may ingest for any site.
func workerSiteScope(r *http.Request) (string, bool) {
	site, ok := r.Context().Value("worker_site_id").(string)
	return site, ok && site != ""
}

// enforceWorkerSiteScope refuses an ingestion whose body names a site other
// than the one the presented per-site token is bound to. It answers true
// when the request may proceed.
func enforceWorkerSiteScope(w http.ResponseWriter, r *http.Request, siteID string) bool {
	bound, scoped := workerSiteScope(r)
	if !scoped {
		return true
	}
	parsed, err := uuid.Parse(siteID)
	if err != nil || parsed.String() != bound {
		http.Error(w, `{"error":"forbidden: worker token is scoped to another site"}`, http.StatusForbidden)
		return false
	}
	return true
}

// workerAuthMiddleware validates the service-to-service shared secret for edge ingestion
func (s *Server) workerAuthMiddleware(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		clientIP := getClientIP(r)
		if workerAuthFailures.exhausted(clientIP) {
			http.Error(w, `{"error":"too many failed attempts"}`, http.StatusTooManyRequests)
			return
		}

		authHeader := r.Header.Get("Authorization")
		if authHeader == "" || !strings.HasPrefix(authHeader, "Bearer ") {
			http.Error(w, `{"error":"unauthorized: missing or invalid Authorization header"}`, http.StatusUnauthorized)
			return
		}

		tokenStr := strings.TrimPrefix(authHeader, "Bearer ")

		// Defense-in-depth: Burned tokens are immediately rejected
		if config.IsBurnedToken(tokenStr) {
			rejectWorkerToken(w, clientIP, `{"error":"unauthorized: burned token rejected"}`)
			return
		}

		boundSite, valid := s.matchWorkerToken(tokenStr)
		if !valid {
			rejectWorkerToken(w, clientIP, `{"error":"unauthorized: invalid worker shared secret"}`)
			return
		}
		if boundSite != "" {
			r = r.WithContext(context.WithValue(r.Context(), "worker_site_id", boundSite))
		}

		next.ServeHTTP(w, r)
	}
}

// authMiddleware validates bearer JWT tokens for operator sessions (wildcard service bypass strictly rejected)
func (s *Server) authMiddleware(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}

		authHeader := r.Header.Get("Authorization")
		if authHeader == "" || !strings.HasPrefix(authHeader, "Bearer ") {
			http.Error(w, `{"error":"unauthorized: missing or invalid Authorization header"}`, http.StatusUnauthorized)
			return
		}

		tokenStr := strings.TrimPrefix(authHeader, "Bearer ")

		// Defense-in-depth: Burned tokens are immediately rejected
		if config.IsBurnedToken(tokenStr) {
			http.Error(w, `{"error":"unauthorized: burned token rejected"}`, http.StatusUnauthorized)
			return
		}

		// ORDER 2 / ORDER 3 Security Hardening: The service token comes from config only and is scoped
		// strictly to edge ingestion routes (workerAuthMiddleware). Any attempt to present the service token
		// to operator or admin routes is strictly denied with HTTP 403 Forbidden.
		_, isServiceToken := s.matchWorkerToken(tokenStr)
		if isServiceToken {
			http.Error(w, `{"error":"forbidden: service token not permitted for operator or admin actions"}`, http.StatusForbidden)
			return
		}

		claims := &UserClaims{}
		signingKey := s.tokenSigningKey
		if len(signingKey) == 0 {
			signingKey = s.jwtSecret
		}

		token, err := jwt.ParseWithClaims(tokenStr, claims, func(t *jwt.Token) (interface{}, error) {
			if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
				return nil, fmt.Errorf("unexpected signing method: %v", t.Header["alg"])
			}
			return signingKey, nil
		}, jwt.WithValidMethods([]string{"HS256"}), jwt.WithExpirationRequired())

		if err != nil || !token.Valid {
			http.Error(w, `{"error":"unauthorized: token invalid or expired"}`, http.StatusUnauthorized)
			return
		}

		if claims.TokenType != "access" {
			http.Error(w, `{"error":"unauthorized: access token required"}`, http.StatusUnauthorized)
			return
		}

		if claims.ID == "" {
			http.Error(w, `{"error":"unauthorized: token missing unique session identifier"}`, http.StatusUnauthorized)
			return
		}

		// Revocation & operator disabled check (ORDER 2 requirement)
		if s.sessions != nil {
			isRevoked, e := s.sessions.IsTokenRevoked(r.Context(), claims.ID)
			if e != nil {
				s.writeError(w, 503, "AUTH_UNAVAILABLE", "Session check unavailable", nil)
				return
			}
			if isRevoked {
				http.Error(w, `{"error":"unauthorized: token has been revoked"}`, http.StatusUnauthorized)
				return
			}
			op, err := s.sessions.GetOperatorState(r.Context(), claims.UserID)
			if err != nil || op.Disabled || claims.CredentialVersion != op.CredentialVersion || claims.Role != op.Role || (op.Role != "admin" && op.Role != "operator") {
				s.writeError(w, 401, "SESSION_EXPIRED", "Session expired. Sign in again.", nil)
				return
			}
			if op.Role == "operator" {
				claims.SiteIDs = narrowSites(claims.SiteIDs, op.AllowedSites)
			}
		} else if s.dbConfigured {
			// A database is configured but no session store is wired: fail closed.
			s.writeError(w, 503, "AUTH_UNAVAILABLE", "Session check unavailable", nil)
			return
		}

		if !s.allowPerUserRequest(w, claims) {
			return
		}
		ctx := context.WithValue(r.Context(), "user_claims", claims)
		serveIdempotent(w, r.WithContext(ctx), claims, next)
	}
}

// AuthorizeSiteAccess validates that the user is authorized to access the requested siteID
func (s *Server) AuthorizeSiteAccess(r *http.Request, targetSiteID string) error {
	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil {
		return fmt.Errorf("unauthorized: missing user claims")
	}
	// A site id is always a UUID; anything else is refused before it reaches the database.
	if _, err := uuid.Parse(targetSiteID); err != nil {
		return fmt.Errorf("invalid site_id")
	}
	if claims.Role == "admin" {
		return nil
	}
	for _, sid := range claims.SiteIDs {
		if strings.EqualFold(sid, targetSiteID) {
			return nil
		}
	}
	return fmt.Errorf("forbidden: user not authorized for site %s", targetSiteID)
}

// resolveRequestedSites resolves the target site(s) for analytical/reporting endpoints.
// For site-scoped operators (non-admin), omitting site_id or specifying "ALL" is strictly forbidden (HTTP 403).
// When a specific site is requested, it must be within the operator's authenticated allowed site claims.
func (s *Server) resolveRequestedSites(r *http.Request, siteID string) ([]string, error) {
	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil {
		return nil, fmt.Errorf("unauthorized: missing user claims")
	}

	isGlobal := claims.Role == "admin"

	if siteID == "" || strings.EqualFold(siteID, "ALL") {
		if !isGlobal {
			return nil, fmt.Errorf("forbidden: site-scoped operator must specify an authorized site_id; ALL/omitted not permitted")
		}
		// Global administrator requesting all active sites
		return s.getActiveSiteIDs(r.Context()), nil
	}

	// A site id is always a UUID; anything else never reaches the database.
	if _, err := uuid.Parse(siteID); err != nil {
		return nil, fmt.Errorf("invalid site_id")
	}

	// Specific site requested: verify site authorization
	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		return nil, err
	}

	return []string{siteID}, nil
}

type timingResponseWriter struct {
	http.ResponseWriter
	start       time.Time
	wroteHeader bool
}

func (trw *timingResponseWriter) WriteHeader(code int) {
	if !trw.wroteHeader {
		duration := time.Since(trw.start)
		trw.Header().Set("X-Response-Time-Ms", fmt.Sprintf("%.3f", float64(duration.Microseconds())/1000.0))
		trw.wroteHeader = true
	}
	trw.ResponseWriter.WriteHeader(code)
}

func (trw *timingResponseWriter) Write(b []byte) (int, error) {
	if !trw.wroteHeader {
		trw.WriteHeader(http.StatusOK)
	}
	return trw.ResponseWriter.Write(b)
}

func (trw *timingResponseWriter) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	if hj, ok := trw.ResponseWriter.(http.Hijacker); ok {
		return hj.Hijack()
	}
	return nil, nil, fmt.Errorf("underlying response writer does not support hijacking")
}

func (trw *timingResponseWriter) Flush() {
	if f, ok := trw.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}

// TimingMiddleware records latency and attaches X-Response-Time-Ms header
func (s *Server) TimingMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tw := &timingResponseWriter{
			ResponseWriter: w,
			start:          time.Now(),
		}
		next.ServeHTTP(tw, r)
	})
}

// BodyLimitMiddleware caps request bodies so no endpoint can be fed an unbounded payload.
// Employee photo/import routes may carry files; every other route is small JSON.
func (s *Server) BodyLimitMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Body != nil && r.Body != http.NoBody {
			limit := int64(1 << 20)
			if strings.Contains(r.URL.Path, "/employees") {
				limit = 12 << 20
			}
			r.Body = http.MaxBytesReader(w, r.Body, limit)
		}
		next.ServeHTTP(w, r)
	})
}

// Handler wraps an http.Handler with production security headers, rate limiter, timing, and CORS middleware
func (s *Server) Handler(mux http.Handler) http.Handler {
	return s.TimingMiddleware(s.CORSMiddleware(s.SecurityHeadersMiddleware(s.RateLimiterMiddleware(s.BodyLimitMiddleware(mux)))))
}

func init() { ws.OriginAllowed = isAllowedOrigin }

// narrowSites keeps only the token's sites that the operator still has in the database, so a
// site removed from an operator takes effect on the next request, not when the token expires.
func narrowSites(claimed, live []string) []string {
	out := make([]string, 0, len(claimed))
	for _, c := range claimed {
		for _, l := range live {
			if strings.EqualFold(c, l) {
				out = append(out, c)
				break
			}
		}
	}
	return out
}
