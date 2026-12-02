package httpapi

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/presentation/ws"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
)

func resetLoginLimiter() { loginLimiter = newStrictRateLimiterFloat(1.0/3.0, 10) }

const hardeningKey = "hardening-test-signing-key-32-bytes!!"

func signedToken(t *testing.T, method jwt.SigningMethod, claims *UserClaims) string {
	t.Helper()
	tok, err := jwt.NewWithClaims(method, claims).SignedString([]byte(hardeningKey))
	if err != nil {
		t.Fatal(err)
	}
	return tok
}

func claimsOf(tokenType string, exp time.Duration) *UserClaims {
	return &UserClaims{
		UserID: uuid.NewString(), Role: "operator", TokenType: tokenType,
		RegisteredClaims: jwt.RegisteredClaims{ID: uuid.NewString(), ExpiresAt: jwt.NewNumericDate(time.Now().Add(exp))},
	}
}

// Bearer tokens that are not fresh access tokens signed with HS256 must never reach a handler.
func TestAuthMiddlewareRejectsWrongTokenShapes(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, hardeningKey)
	reached := false
	h := s.authMiddleware(func(w http.ResponseWriter, r *http.Request) { reached = true })
	cases := map[string]string{
		"refresh token used as access": signedToken(t, jwt.SigningMethodHS256, claimsOf("refresh", time.Hour)),
		"untyped token":                signedToken(t, jwt.SigningMethodHS256, claimsOf("", time.Hour)),
		"expired access token":         signedToken(t, jwt.SigningMethodHS256, claimsOf("access", -time.Minute)),
		"HS512 token":                  signedToken(t, jwt.SigningMethodHS512, claimsOf("access", time.Hour)),
		"no expiry":                    signedToken(t, jwt.SigningMethodHS256, &UserClaims{UserID: "u", TokenType: "access", RegisteredClaims: jwt.RegisteredClaims{ID: "x"}}),
		"alg none":                     "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJ1c2VyX2lkIjoieCIsInJvbGUiOiJhZG1pbiJ9.",
		"garbage":                      "not-a-jwt",
	}
	for name, tok := range cases {
		r := httptest.NewRequest("GET", "/", nil)
		r.Header.Set("Authorization", "Bearer "+tok)
		w := httptest.NewRecorder()
		h(w, r)
		if w.Code != http.StatusUnauthorized || reached {
			t.Errorf("%s: want 401 and no handler call, got %d reached=%v", name, w.Code, reached)
		}
	}
	// Signed with another key.
	other, _ := jwt.NewWithClaims(jwt.SigningMethodHS256, claimsOf("access", time.Hour)).SignedString([]byte("some-other-key-some-other-key-123"))
	r := httptest.NewRequest("GET", "/", nil)
	r.Header.Set("Authorization", "Bearer "+other)
	w := httptest.NewRecorder()
	h(w, r)
	if w.Code != http.StatusUnauthorized {
		t.Errorf("foreign key: %d", w.Code)
	}
}

func TestCORSAllowsOnlyLoopbackAndConfiguredOrigins(t *testing.T) {
	t.Setenv("EDGED_ALLOWED_ORIGINS", "https://shawaf.company.example, http://10.0.0.5:8080")
	s := NewServer(nil, nil, nil, nil, nil, hardeningKey)
	h := s.CORSMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	check := func(origin string, wantAllowed bool) {
		r := httptest.NewRequest("GET", "/", nil)
		r.Header.Set("Origin", origin)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		got := w.Header().Get("Access-Control-Allow-Origin")
		if wantAllowed && got != origin || !wantAllowed && got != "" {
			t.Errorf("origin %q: allow-origin=%q want allowed=%v", origin, got, wantAllowed)
		}
		if !wantAllowed && w.Header().Get("Access-Control-Allow-Credentials") != "" {
			t.Errorf("origin %q must never receive credentialed CORS", origin)
		}
	}
	check("http://localhost:5000", true)
	check("http://127.0.0.1:8080", true)
	check("https://shawaf.company.example", true)
	check("http://10.0.0.5:8080", true)
	check("https://evil.example", false)
	check("null", false)
	check("http://localhost.evil.example", false)
	check("https://shawaf.company.example.evil.example", false)
	check("http://user@localhost", false)
}

func TestBodyLimitStopsOversizedRequests(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, hardeningKey)
	var readErr error
	h := s.BodyLimitMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, readErr = io.ReadAll(r.Body)
	}))
	h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("POST", "/api/v1/alerts/actions", bytes.NewReader(make([]byte, 2<<20))))
	if readErr == nil {
		t.Fatal("2 MiB JSON body must be refused")
	}
	h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("POST", "/api/v1/sites/x/employees", bytes.NewReader(make([]byte, 2<<20))))
	if readErr != nil {
		t.Fatalf("employee upload up to 12 MiB must still work: %v", readErr)
	}
}

func TestInternalErrorsNeverLeakCause(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, hardeningKey)
	w := httptest.NewRecorder()
	s.fail(w, http.StatusInternalServerError, "Employee could not be saved.", errors.New(`pq: relation "employees" violates secret_column constraint`))
	body := w.Body.String()
	if strings.Contains(body, "pq:") || strings.Contains(body, "secret_column") || !strings.Contains(body, "ref ") || !strings.Contains(w.Header().Get("Content-Type"), "json") {
		t.Fatalf("leaky or malformed error body: %s", body)
	}
}

func TestLoginLimiterSlowsGuessing(t *testing.T) {
	l := newRateLimiterFloat(1.0/3.0, 10)
	allowed := 0
	for i := 0; i < 100; i++ {
		if l.allow("198.51.100.7") {
			allowed++
		}
	}
	if allowed != 10 {
		t.Fatalf("a burst of 100 rapid guesses must pass only the burst of 10, got %d", allowed)
	}
	if !l.allow("198.51.100.8") {
		t.Fatal("another client must not be affected")
	}
}

func TestSecurityHeadersPresent(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, hardeningKey)
	w := httptest.NewRecorder()
	s.SecurityHeadersMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {})).ServeHTTP(w, httptest.NewRequest("GET", "/", nil).WithContext(context.Background()))
	for _, k := range []string{"X-Content-Type-Options", "X-Frame-Options", "Content-Security-Policy", "Strict-Transport-Security"} {
		if w.Header().Get(k) == "" {
			t.Errorf("missing %s", k)
		}
	}
}

func TestWebSocketRefusesForeignOrigin(t *testing.T) {
	if ws.OriginAllowed == nil || ws.OriginAllowed("https://evil.example") || !ws.OriginAllowed("http://127.0.0.1:3000") {
		t.Fatal("websocket origin policy must match CORS: loopback allowed, foreign refused")
	}
}

func TestRateLimiterFullTableStillServesNewClients(t *testing.T) {
	l := newRateLimiterFloat(1, 5)
	for i := 0; i < maxTrackedVisitors; i++ {
		if !l.allow(fmt.Sprintf("10.%d.%d.%d", i>>16&255, i>>8&255, i&255)) {
			t.Fatalf("client %d refused before the table was full", i)
		}
	}
	if !l.allow("203.0.113.9") {
		t.Fatal("a new client was refused because the table was full")
	}
	if l.tracked() > maxTrackedVisitors {
		t.Fatalf("table grew past its bound: %d", l.tracked())
	}
}

func TestRateLimiterFloodCannotEvictLockedClient(t *testing.T) {
	l := newRateLimiterFloat(0.0001, 3)
	for i := 0; i < 3; i++ {
		l.allow("198.51.100.7")
	}
	if l.allow("198.51.100.7") {
		t.Fatal("client should be locked out")
	}
	for i := 0; i < maxTrackedVisitors*2; i++ {
		l.allow(fmt.Sprintf("10.%d.%d.%d", i>>16&255, i>>8&255, i&255))
	}
	if l.allow("198.51.100.7") {
		t.Fatal("a flood of fake addresses reset a locked-out client")
	}
}

func TestRateLimiterGroupsIPv6ByPrefix(t *testing.T) {
	l := newRateLimiterFloat(0.0001, 2)
	l.allow("2001:db8:1:2::1")
	l.allow("2001:db8:1:2::2")
	if l.allow("2001:db8:1:2::ffff") {
		t.Fatal("addresses in one /64 must share a bucket")
	}
	if !l.allow("2001:db8:1:3::1") {
		t.Fatal("another /64 must have its own bucket")
	}
}

func TestRateLimiterNewClientsStillServedWhenShardFullOfThrottled(t *testing.T) {
	l := newRateLimiterFloat(0.0001, 3)
	target := l.shardFor("10.0.0.0")
	// Throttle shardCapacity clients that all land in one shard, so no entry there may be evicted.
	var locked []string
	for i := 0; len(locked) < shardCapacity; i++ {
		ip := fmt.Sprintf("10.%d.%d.%d", i>>16&255, i>>8&255, i&255)
		if l.shardFor(ip) != target {
			continue
		}
		for j := 0; j < 4; j++ {
			l.allow(ip)
		}
		locked = append(locked, ip)
	}
	served := 0
	for i := 0; i < 400 && served == 0; i++ {
		ip := fmt.Sprintf("203.0.%d.%d", i>>8&255, i&255)
		if l.shardFor(ip) == target && l.allow(ip) {
			served++
		}
	}
	// More fake clients for the same shard must not push the locked ones out.
	for i := 0; i < 5000; i++ {
		ip := fmt.Sprintf("172.16.%d.%d", i>>8&255, i&255)
		if l.shardFor(ip) == target {
			l.allow(ip)
		}
	}
	for _, ip := range locked {
		if l.allow(ip) {
			t.Fatalf("locked client %s was let back in by a flood", ip)
		}
	}
	if served == 0 {
		t.Fatal("a new client was refused outright while the untracked bucket still had tokens")
	}
}

// throttledShard fills one shard with shardCapacity clients that are all locked out, and returns that shard
// index. No entry in it can be evicted, so the shard is full for every new client that lands there.
func throttledShard(t *testing.T, l *RateLimiter) int {
	t.Helper()
	target := l.shardIndex("10.0.0.0")
	locked := 0
	for i := 0; locked < shardCapacity; i++ {
		ip := fmt.Sprintf("10.%d.%d.%d", i>>16&255, i>>8&255, i&255)
		if l.shardIndex(ip) != target {
			continue
		}
		for j := 0; j < 4; j++ {
			l.allow(ip)
		}
		locked++
	}
	return target
}

func TestRateLimiterShardKeyIsRandomPerProcess(t *testing.T) {
	a := newRateLimiterFloat(1, 1)
	b := newRateLimiterFloat(1, 1)
	if a.key == b.key {
		t.Fatal("two limiters got the same shard key")
	}
	moved := 0
	for i := 0; i < 256; i++ {
		ip := fmt.Sprintf("192.0.2.%d", i)
		if a.shardIndex(ip) != a.shardIndex(ip) {
			t.Fatalf("placement of %s changed within one limiter", ip)
		}
		if a.shardIndex(ip) != b.shardIndex(ip) {
			moved++
		}
	}
	if moved == 0 {
		t.Fatal("placement does not depend on the per-process key")
	}
}

func TestStrictLimiterRefusesNewClientWhenShardFullOfThrottled(t *testing.T) {
	l := newStrictRateLimiterFloat(0.0001, 3)
	target := throttledShard(t, l)
	checked := 0
	for i := 0; checked < 50; i++ {
		ip := fmt.Sprintf("198.18.%d.%d", i>>8&255, i&255)
		if l.shardIndex(ip) != target {
			continue
		}
		checked++
		if l.allow(ip) {
			t.Fatalf("new client %s was served from a shared bucket", ip)
		}
	}
	if l.tracked() > maxTrackedVisitors {
		t.Fatalf("table grew past its bound: %d", l.tracked())
	}
}

func TestWorkerTokenNeverAnsweredUnthrottledWhenFailureCannotBeRecorded(t *testing.T) {
	saved := workerAuthFailures
	defer func() { workerAuthFailures = saved }()
	workerAuthFailures = newStrictRateLimiterFloat(0.0001, 3)
	target := throttledShard(t, workerAuthFailures)
	attacker := ""
	for i := 0; attacker == ""; i++ {
		if ip := fmt.Sprintf("203.0.%d.%d", i>>8&255, i&255); workerAuthFailures.shardIndex(ip) == target {
			attacker = ip
		}
	}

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
	for i := 0; i < 5; i++ {
		if got := call(attacker, "wrong-guess"); got != http.StatusTooManyRequests {
			t.Fatalf("guess %d from an uncountable address got %d, want 429", i, got)
		}
	}
	if got := call(attacker, "0123456789abcdef0123456789abcdef"); got != http.StatusOK {
		t.Fatalf("a correct token must still be accepted, got %d", got)
	}
}
