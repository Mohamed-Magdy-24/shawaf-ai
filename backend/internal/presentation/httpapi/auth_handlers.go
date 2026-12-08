package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

var (
	// Login limiter: burst of 10 attempts per client address, then one attempt every 3 seconds.
	loginLimiter = newStrictRateLimiterFloat(1.0/3.0, 10)
)

var dummyArgonHash = func() string { h, _ := crypto.HashPassword(uuid.NewString()); return h }()

// Use the direct peer. Untrusted forwarding headers must not bypass rate limits.
// getClientIP is the address the limiter and lockout count against. X-Forwarded-For is believed
// only when EDGED_TRUST_PROXY=true and the connection comes from a private or loopback address
// (the HTTPS proxy in the same compose network). Otherwise a caller could pick its own address.
func getClientIP(r *http.Request) string {
	if os.Getenv("EDGED_TRUST_PROXY") == "true" {
		if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
			if peer := net.ParseIP(host); peer != nil && (peer.IsPrivate() || peer.IsLoopback()) {
				parts := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
				if last := net.ParseIP(strings.TrimSpace(parts[len(parts)-1])); last != nil {
					return last.String()
				}
			}
		}
	}
	ip := r.RemoteAddr
	if host, _, err := net.SplitHostPort(r.RemoteAddr); err == nil {
		return host
	}
	if parsed := net.ParseIP(ip); parsed != nil {
		return parsed.String()
	}
	if strings.Contains(ip, ":") {
		return strings.Split(ip, ":")[0]
	}
	return ip
}

// UserClaims defines JWT access token structure
type UserClaims struct {
	UserID            string   `json:"user_id"`
	SiteIDs           []string `json:"site_ids"`
	Role              string   `json:"role"`
	FullName          string   `json:"full_name"`
	TokenType         string   `json:"token_type,omitempty"`
	CredentialVersion int64    `json:"credential_version"`
	jwt.RegisteredClaims
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	clientIP := getClientIP(r)
	if !loginLimiter.allow(clientIP) {
		s.writeError(w, http.StatusTooManyRequests, "RATE_LIMITED", "too many login attempts; retry in 60 seconds", nil)
		return
	}

	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	// Audit rows must never store attacker-sized or control-character input.
	auditUser := strings.Map(func(r rune) rune {
		if r < 32 || r == 127 {
			return -1
		}
		return r
	}, req.Username)
	if len(auditUser) > 64 {
		auditUser = auditUser[:64]
	}

	if s.credentials == nil {
		http.Error(w, `{"error":"database unavailable"}`, http.StatusServiceUnavailable)
		return
	}

	op, err := s.credentials.FindOperatorForLogin(r.Context(), req.Username)
	userID, role, passwordHash, displayName := op.ID, op.Role, op.PasswordHash, op.DisplayName
	allowedSites, disabled, version := op.AllowedSites, op.Disabled, op.CredentialVersion
	var found bool
	found = err == nil && (role == "admin" || role == "operator")
	if op.LockedUntil != nil && op.LockedUntil.After(time.Now()) {
		// A lock stops guessing, but must not let a stranger lock the real
		// owner out — nor confirm the account exists. Unknown usernames can
		// never be locked, so answering LOGIN_LOCKED to a wrong password
		// would be an existence oracle that undoes the dummy-hash work
		// below. A wrong password gets the same generic 401 as any other
		// bad sign-in; only a caller who proves the password learns about
		// the lock — and the owner at an address that has signed in to this
		// account before still gets through.
		bypass := false
		if found {
			ok, vErr := crypto.VerifyPassword(req.Password, passwordHash)
			if errors.Is(vErr, crypto.ErrBusy) {
				s.writeLoginBusy(w)
				return
			}
			if vErr == nil && ok {
				if !s.credentials.HasSignedInFromIP(r.Context(), userID, clientIP) {
					s.writeError(w, 429, "LOGIN_LOCKED", "Too many attempts. Try again in 15 minutes.", nil)
					return
				}
				bypass = true
			}
		}
		if !bypass {
			s.LogAuditAction(r.Context(), "", userID, "LOGIN_FAILURE", "operators", map[string]interface{}{
				"username": auditUser, "ip": clientIP, "reason": "account_locked",
			})
			http.Error(w, `{"error":"invalid credentials"}`, http.StatusUnauthorized)
			return
		}
	}

	if allowedSites == nil {
		allowedSites = []string{}
	}

	// Constant-time mitigation against user enumeration: run dummy Argon2id hash on user-not-found path
	if !found {
		if _, dErr := crypto.VerifyPassword(req.Password, dummyArgonHash); errors.Is(dErr, crypto.ErrBusy) {
			s.writeLoginBusy(w)
			return
		}
		s.LogAuditAction(r.Context(), "", "", "LOGIN_FAILURE", "operators", map[string]interface{}{
			"username": auditUser, "ip": clientIP, "reason": "user_not_found",
		})
		http.Error(w, `{"error":"invalid credentials"}`, http.StatusUnauthorized)
		return
	}

	// Verify password first so timing is identical for valid vs invalid credentials
	valid, vErr := crypto.VerifyPassword(req.Password, passwordHash)
	if errors.Is(vErr, crypto.ErrBusy) {
		s.writeLoginBusy(w)
		return
	}
	if vErr != nil || !valid {
		s.credentials.RecordFailedLogin(r.Context(), userID)
		s.LogAuditAction(r.Context(), "", userID, "LOGIN_FAILURE", "operators", map[string]interface{}{
			"username": auditUser, "ip": clientIP, "reason": "bad_password",
		})
		http.Error(w, `{"error":"invalid credentials"}`, http.StatusUnauthorized)
		return
	}

	if disabled {
		s.LogAuditAction(r.Context(), "", userID, "LOGIN_FAILURE", "operators", map[string]interface{}{
			"username": auditUser, "ip": clientIP, "reason": "account_disabled",
		})
		s.writeError(w, http.StatusForbidden, "ACCOUNT_DISABLED", "This account is disabled. Contact your IT admin.", nil)
		return
	}

	s.credentials.ClearFailedLogins(r.Context(), userID)
	tokenID := uuid.New().String()
	signingKey := s.tokenSigningKey
	if len(signingKey) == 0 {
		signingKey = s.jwtSecret
	}

	// Short-lived Access Token (12 hours max per ORDER 2, configured to 12h for operator shift)
	accessClaims := &UserClaims{
		UserID:            userID,
		SiteIDs:           allowedSites,
		Role:              role,
		FullName:          displayName,
		TokenType:         "access",
		CredentialVersion: version,
		RegisteredClaims: jwt.RegisteredClaims{
			ID:        tokenID,
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(12 * time.Hour)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			Subject:   userID,
		},
	}
	accessToken, err := jwt.NewWithClaims(jwt.SigningMethodHS256, accessClaims).SignedString(signingKey)
	if err != nil {
		http.Error(w, `{"error":"failed to generate access token"}`, http.StatusInternalServerError)
		return
	}

	// Refresh token (7 days). Single use: each refresh swaps it for a new one in the same family.
	refreshToken, err := s.issueRefreshToken(r.Context(), userID, version, uuid.New().String(), signingKey)
	if err != nil {
		http.Error(w, `{"error":"failed to generate refresh token"}`, http.StatusInternalServerError)
		return
	}

	firstSite := ""
	if len(allowedSites) > 0 {
		firstSite = allowedSites[0]
	}
	s.LogAuditAction(r.Context(), firstSite, userID, "LOGIN_SUCCESS", "operators", map[string]interface{}{
		"username": auditUser, "role": role, "ip": clientIP, "token_id": tokenID,
	})

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data": map[string]interface{}{
			"token":         accessToken,
			"refresh_token": refreshToken,
			"user_id":       userID,
			"full_name":     displayName,
			"role":          role,
			"site_ids":      allowedSites,
			"expires_in":    43200,
		},
		"token":         accessToken,
		"refresh_token": refreshToken,
		"user_id":       userID,
		"full_name":     displayName,
		"role":          role,
		"site_ids":      allowedSites,
		"expires_in":    43200,
	})
}

func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
		return
	}

	if s.credentials == nil {
		s.writeError(w, 503, "LOGOUT_FAILED", "Sign-out could not be confirmed. Try again.", nil)
		return
	}
	// Logout invalidates every token of this account, including retained refresh tokens.
	if e := s.credentials.SignOutEverywhere(r.Context(), claims.UserID, claims.ID, time.Now().Add(7*24*time.Hour)); e != nil {
		s.writeError(w, 503, "LOGOUT_FAILED", "Sign-out could not be confirmed.", nil)
		return
	}
	if s.wsHub != nil {
		s.wsHub.DisconnectUser(claims.UserID)
	}

	s.LogAuditAction(r.Context(), "", claims.UserID, "LOGOUT", "operators", map[string]interface{}{
		"username": claims.FullName,
		"token_id": claims.ID,
	})

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"success": true,
		"message": "operator session revoked successfully",
	})
}

func (s *Server) handleRefreshToken(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	var req struct {
		RefreshToken string `json:"refresh_token"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req); err != nil || req.RefreshToken == "" {
		http.Error(w, `{"error":"invalid refresh token payload"}`, http.StatusBadRequest)
		return
	}

	signingKey := s.tokenSigningKey
	if len(signingKey) == 0 {
		signingKey = s.jwtSecret
	}

	claims := &UserClaims{}
	token, err := jwt.ParseWithClaims(req.RefreshToken, claims, func(t *jwt.Token) (interface{}, error) {
		return signingKey, nil
	}, jwt.WithValidMethods([]string{"HS256"}), jwt.WithExpirationRequired())
	if err != nil || !token.Valid || claims.TokenType != "refresh" {
		http.Error(w, `{"error":"invalid or expired refresh token"}`, http.StatusUnauthorized)
		return
	}

	if s.credentials == nil {
		s.writeError(w, 503, "AUTH_UNAVAILABLE", "Session check unavailable", nil)
		return
	}
	op, opErr := s.credentials.GetOperatorRefreshState(r.Context(), claims.UserID)
	role, username, allowedSites, disabled, version := op.Role, op.Username, op.AllowedSites, op.Disabled, op.CredentialVersion
	if opErr != nil || disabled || version != claims.CredentialVersion || (role != "admin" && role != "operator") {
		s.writeError(w, 401, "SESSION_EXPIRED", "Session expired. Sign in again.", nil)
		return
	}

	// Single-use rotation. Exactly one caller can flip used_at for a token id.
	familyID, rotated := s.credentials.RotateRefreshToken(r.Context(), claims.ID, claims.UserID)
	if !rotated {
		if usedFamily, wasUsed := s.credentials.UsedRefreshTokenFamily(r.Context(), claims.ID, claims.UserID); wasUsed {
			// An already-used token came back: it was copied. End the family and sign the account out everywhere.
			s.credentials.RevokeRefreshFamily(r.Context(), usedFamily, claims.UserID)
			s.LogAuditAction(r.Context(), "", claims.UserID, "REFRESH_TOKEN_REUSE", "operators", map[string]interface{}{"family_id": usedFamily})
		}
		s.writeError(w, 401, "SESSION_EXPIRED", "Session expired. Sign in again.", nil)
		return
	}
	newRefresh, err := s.issueRefreshToken(r.Context(), claims.UserID, version, familyID, signingKey)
	if err != nil {
		http.Error(w, `{"error":"failed to generate refresh token"}`, http.StatusInternalServerError)
		return
	}

	if allowedSites == nil {
		allowedSites = []string{}
	}

	newTokenID := uuid.New().String()
	newAccessClaims := &UserClaims{
		UserID:            claims.UserID,
		SiteIDs:           allowedSites,
		Role:              role,
		FullName:          username,
		TokenType:         "access",
		CredentialVersion: version,
		RegisteredClaims: jwt.RegisteredClaims{
			ID:        newTokenID,
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(12 * time.Hour)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			Subject:   claims.UserID,
		},
	}
	newAccessToken, err := jwt.NewWithClaims(jwt.SigningMethodHS256, newAccessClaims).SignedString(signingKey)
	if err != nil {
		http.Error(w, `{"error":"failed to generate access token"}`, http.StatusInternalServerError)
		return
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"token":         newAccessToken,
		"refresh_token": newRefresh,
		"expires_in":    43200,
	})
}

// issueRefreshToken signs a refresh token and records it so it can be used exactly once.
func (s *Server) issueRefreshToken(ctx context.Context, userID string, version int64, familyID string, key []byte) (string, error) {
	id := uuid.New().String()
	exp := time.Now().Add(7 * 24 * time.Hour)
	claims := &UserClaims{
		UserID:            userID,
		TokenType:         "refresh",
		CredentialVersion: version,
		RegisteredClaims: jwt.RegisteredClaims{
			ID:        id,
			ExpiresAt: jwt.NewNumericDate(exp),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			Subject:   userID,
		},
	}
	signed, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(key)
	if err != nil {
		return "", err
	}
	if s.credentials != nil {
		if err := s.credentials.StoreRefreshToken(ctx, id, familyID, userID, exp); err != nil {
			return "", err
		}
	}
	return signed, nil
}

func (s *Server) handleWSTicket(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.UserID == "" || claims.ExpiresAt == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator session required for websocket ticket", nil)
		return
	}

	var req struct {
		SiteID string `json:"site_id"`
	}
	_ = json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req)

	userID := claims.UserID
	siteID := req.SiteID
	if siteID == "" && len(claims.SiteIDs) > 0 {
		siteID = claims.SiteIDs[0]
	}
	if siteID != "" {
		if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
			return
		}
	}

	ticket := s.wsHub.CreateCheckedTicket(siteID, userID, func() bool { return s.liveSessionValid(claims, siteID) }, claims.ExpiresAt.Time)
	s.LogAuditAction(r.Context(), siteID, userID, "WS_TICKET_MINTED", "ws_tickets", map[string]interface{}{
		"operator": claims.FullName,
	})

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data": map[string]interface{}{
			"ticket":     ticket,
			"expires_in": 30,
		},
		"ticket":     ticket,
		"expires_in": 30,
	})
}

// writeLoginBusy answers 503 when the server is already checking as many passwords as memory allows.
// It does not count as a failed attempt, so a flood cannot lock a real operator out.
func (s *Server) writeLoginBusy(w http.ResponseWriter) {
	w.Header().Set("Retry-After", "2")
	s.writeError(w, http.StatusServiceUnavailable, "LOGIN_BUSY", "The server is busy. Try again in a moment.", nil)
}
