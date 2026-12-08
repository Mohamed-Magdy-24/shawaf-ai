package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

// A locked account must not be an existence oracle: unknown usernames can
// never be locked, so a lock response to a WRONG password would confirm the
// account is real. These tests pin the three answers of the locked branch:
// wrong password → the generic 401; correct password from a new address →
// LOGIN_LOCKED; correct password from an address that signed in before →
// the lock is bypassed and the sign-in completes.

type fakeCredentialStore struct {
	op        ports.OperatorLogin
	signedIPs map[string]bool
}

func (f *fakeCredentialStore) FindOperatorForLogin(context.Context, string) (ports.OperatorLogin, error) {
	return f.op, nil
}
func (f *fakeCredentialStore) RecordFailedLogin(context.Context, string) {}
func (f *fakeCredentialStore) ClearFailedLogins(context.Context, string) {}
func (f *fakeCredentialStore) HasSignedInFromIP(_ context.Context, _, ip string) bool {
	return f.signedIPs[ip]
}
func (f *fakeCredentialStore) SignOutEverywhere(context.Context, string, string, time.Time) error {
	return nil
}
func (f *fakeCredentialStore) GetOperatorRefreshState(context.Context, string) (ports.OperatorRefreshState, error) {
	return ports.OperatorRefreshState{}, nil
}
func (f *fakeCredentialStore) RotateRefreshToken(context.Context, string, string) (string, bool) {
	return "", false
}
func (f *fakeCredentialStore) UsedRefreshTokenFamily(context.Context, string, string) (string, bool) {
	return "", false
}
func (f *fakeCredentialStore) RevokeRefreshFamily(context.Context, string, string) {}
func (f *fakeCredentialStore) StoreRefreshToken(context.Context, string, string, string, time.Time) error {
	return nil
}

func lockedLoginServer(t *testing.T, signedIPs map[string]bool) *Server {
	t.Helper()
	hash, err := crypto.HashPassword("Correct-Horse-2026!")
	if err != nil {
		t.Fatal(err)
	}
	until := time.Now().Add(10 * time.Minute)
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.credentials = &fakeCredentialStore{
		op: ports.OperatorLogin{
			ID: "11111111-1111-4111-8111-111111111111", PasswordHash: hash,
			Role: "operator", DisplayName: "Locked Operator", LockedUntil: &until,
		},
		signedIPs: signedIPs,
	}
	return s
}

func loginAttempt(s *Server, password, ip string) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{"username": "locked-op", "password": password})
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(string(body)))
	req.RemoteAddr = ip + ":1234"
	rec := httptest.NewRecorder()
	s.handleLogin(rec, req)
	return rec
}

func TestLockedAccountWrongPasswordIsGeneric401(t *testing.T) {
	resetLoginLimiter()
	s := lockedLoginServer(t, nil)
	rec := loginAttempt(s, "wrong-password-123", "198.51.100.41")
	if rec.Code != http.StatusUnauthorized || !strings.Contains(rec.Body.String(), "invalid credentials") {
		t.Fatalf("wrong password on a locked account must be the generic 401, got %d %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "LOGIN_LOCKED") {
		t.Fatalf("the lock must not be revealed to a wrong password: %s", rec.Body.String())
	}
}

func TestLockedAccountCorrectPasswordFromNewAddressIsLocked(t *testing.T) {
	resetLoginLimiter()
	s := lockedLoginServer(t, nil)
	rec := loginAttempt(s, "Correct-Horse-2026!", "198.51.100.42")
	if rec.Code != http.StatusTooManyRequests || !strings.Contains(rec.Body.String(), "LOGIN_LOCKED") {
		t.Fatalf("correct password from an unrecognized address must be LOGIN_LOCKED, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestLockedAccountOwnerFromKnownAddressGetsThrough(t *testing.T) {
	resetLoginLimiter()
	s := lockedLoginServer(t, map[string]bool{"198.51.100.43": true})
	rec := loginAttempt(s, "Correct-Horse-2026!", "198.51.100.43")
	if rec.Code != http.StatusOK {
		t.Fatalf("the owner at a previously used address must sign in despite the lock, got %d %s", rec.Code, rec.Body.String())
	}
}
