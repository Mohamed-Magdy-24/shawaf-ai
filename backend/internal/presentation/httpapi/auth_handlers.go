package httpapi

import (
	"database/sql"
	"encoding/json"
	"net"
	"net/http"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/lib/pq"
)

var (
	// Rate limiter: 5 attempts burst 10 per IP
	loginLimiter = NewRateLimiter(5, 10)
)

const dummyArgonHash = "$argon2id$v=19$m=65536,t=3,p=4$2dlbQGJ5+bwwXKiJXY+x+Q$vD95L7DhgjK8bcf/FDYaYV9K9uKObrczjJ3K70lyFr4"

// getClientIP extracts real client IP behind reverse proxy via X-Forwarded-For or X-Real-IP
func getClientIP(r *http.Request) string {
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		parts := strings.Split(xff, ",")
		ip := strings.TrimSpace(parts[0])
		if ip != "" {
			return ip
		}
	}
	if xri := r.Header.Get("X-Real-IP"); xri != "" {
		ip := strings.TrimSpace(xri)
		if ip != "" {
			return ip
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
	UserID    string   `json:"user_id"`
	SiteIDs   []string `json:"site_ids"`
	Role      string   `json:"role"`
	FullName  string   `json:"full_name"`
	TokenType string   `json:"token_type,omitempty"`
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
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}

	if s.db == nil {
		http.Error(w, `{"error":"database unavailable"}`, http.StatusServiceUnavailable)
		return
	}

	var userID, role, passwordHash, displayName string
	var allowedSites []string
	var disabled bool
	var found bool

	// 1. Check primary operators table (ORDER 2 requirement)
	opQuery := `SELECT id, password_hash, role, display_name, allowed_sites, disabled FROM operators WHERE username = $1`
	err := s.db.QueryRowContext(r.Context(), opQuery, req.Username).Scan(
		&userID, &passwordHash, &role, &displayName, pq.Array(&allowedSites), &disabled,
	)
	if err == nil {
		found = true
	} else {
		// 2. Fallback check on users table (backwards compatibility)
		var siteID sql.NullString
		uQuery := `SELECT id, password_hash, role, site_id FROM users WHERE username = $1`
		uErr := s.db.QueryRowContext(r.Context(), uQuery, req.Username).Scan(&userID, &passwordHash, &role, &siteID)
		if uErr == nil {
			found = true
			displayName = req.Username
			disabled = false
			if siteID.Valid && strings.TrimSpace(siteID.String) != "" {
				allowedSites = []string{strings.TrimSpace(siteID.String)}
			} else {
				// Fail closed: zero assigned sites get ZERO sites (no fallback to seed UUIDs)
				allowedSites = []string{}
			}
		}
	}

	if allowedSites == nil {
		allowedSites = []string{}
	}

	// Constant-time mitigation against user enumeration: run dummy Argon2id hash on user-not-found path
	if !found {
		_, _ = crypto.VerifyPassword(req.Password, dummyArgonHash)
		s.LogAuditAction(r.Context(), "", "", "LOGIN_FAILURE", "operators", map[string]interface{}{
			"username": req.Username, "ip": clientIP, "reason": "user_not_found",
		})
		http.Error(w, `{"error":"invalid credentials"}`, http.StatusUnauthorized)
		return
	}

	// Verify password first so timing is identical for valid vs invalid credentials
	valid, vErr := crypto.VerifyPassword(req.Password, passwordHash)
	if vErr != nil || !valid {
		s.LogAuditAction(r.Context(), "", userID, "LOGIN_FAILURE", "operators", map[string]interface{}{
			"username": req.Username, "ip": clientIP, "reason": "bad_password",
		})
		http.Error(w, `{"error":"invalid credentials"}`, http.StatusUnauthorized)
		return
	}

	if disabled {
		s.LogAuditAction(r.Context(), "", userID, "LOGIN_FAILURE", "operators", map[string]interface{}{
			"username": req.Username, "ip": clientIP, "reason": "account_disabled",
		})
		s.writeError(w, http.StatusForbidden, "ACCOUNT_DISABLED", "operator account is deactivated", nil)
		return
	}

	tokenID := uuid.New().String()
	signingKey := s.tokenSigningKey
	if len(signingKey) == 0 {
		signingKey = s.jwtSecret
	}

	// Short-lived Access Token (12 hours max per ORDER 2, configured to 12h for operator shift)
	accessClaims := &UserClaims{
		UserID:    userID,
		SiteIDs:   allowedSites,
		Role:      role,
		FullName:  displayName,
		TokenType: "access",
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

	// Refresh Token (7 days)
	refreshClaims := &UserClaims{
		UserID:    userID,
		TokenType: "refresh",
		RegisteredClaims: jwt.RegisteredClaims{
			ID:        uuid.New().String(),
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(7 * 24 * time.Hour)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			Subject:   userID,
		},
	}
	refreshToken, err := jwt.NewWithClaims(jwt.SigningMethodHS256, refreshClaims).SignedString(signingKey)
	if err != nil {
		http.Error(w, `{"error":"failed to generate refresh token"}`, http.StatusInternalServerError)
		return
	}

	firstSite := ""
	if len(allowedSites) > 0 {
		firstSite = allowedSites[0]
	}
	s.LogAuditAction(r.Context(), firstSite, userID, "LOGIN_SUCCESS", "operators", map[string]interface{}{
		"username": req.Username, "role": role, "ip": clientIP, "token_id": tokenID,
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

	if s.db != nil && claims.ID != "" {
		exp := time.Now().Add(12 * time.Hour)
		if claims.ExpiresAt != nil {
			exp = claims.ExpiresAt.Time
		}
		_, _ = s.db.ExecContext(r.Context(), `
			INSERT INTO revoked_tokens (token_id, operator_id, expires_at)
			VALUES ($1, $2, $3)
			ON CONFLICT (token_id) DO NOTHING
		`, claims.ID, claims.UserID, exp)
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
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.RefreshToken == "" {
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
	})
	if err != nil || !token.Valid || claims.TokenType != "refresh" {
		http.Error(w, `{"error":"invalid or expired refresh token"}`, http.StatusUnauthorized)
		return
	}

	var role, username string
	var allowedSites []string
	var disabled bool

	// Check operator
	opErr := s.db.QueryRowContext(r.Context(), `SELECT username, role, allowed_sites, disabled FROM operators WHERE id = $1`, claims.UserID).Scan(
		&username, &role, pq.Array(&allowedSites), &disabled,
	)
	if opErr != nil {
		var siteID sql.NullString
		uErr := s.db.QueryRowContext(r.Context(), `SELECT username, role, site_id FROM users WHERE id = $1`, claims.UserID).Scan(
			&username, &role, &siteID,
		)
		if uErr != nil {
			http.Error(w, `{"error":"user not found"}`, http.StatusUnauthorized)
			return
		}
		if siteID.Valid && strings.TrimSpace(siteID.String) != "" {
			allowedSites = []string{strings.TrimSpace(siteID.String)}
		} else {
			// Fail closed: user with no assigned sites gets ZERO sites (no fallback to seed UUIDs)
			allowedSites = []string{}
		}
	} else if disabled {
		http.Error(w, `{"error":"operator account has been deactivated"}`, http.StatusForbidden)
		return
	}

	if allowedSites == nil {
		allowedSites = []string{}
	}

	newTokenID := uuid.New().String()
	newAccessClaims := &UserClaims{
		UserID:    claims.UserID,
		SiteIDs:   allowedSites,
		Role:      role,
		FullName:  username,
		TokenType: "access",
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
		"token":      newAccessToken,
		"expires_in": 43200,
	})
}

func (s *Server) handleWSTicket(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator session required for websocket ticket", nil)
		return
	}

	var req struct {
		SiteID string `json:"site_id"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)

	userID := claims.UserID
	siteID := req.SiteID
	if siteID == "" && len(claims.SiteIDs) > 0 {
		siteID = claims.SiteIDs[0]
	}
	if siteID != "" {
		if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error(), nil)
			return
		}
	}

	ticket := s.wsHub.CreateTicket(siteID, userID)
	s.LogAuditAction(r.Context(), siteID, userID, "WS_TICKET_MINTED", "ws_tickets", map[string]interface{}{
		"operator": claims.FullName,
		"ticket":   ticket,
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
