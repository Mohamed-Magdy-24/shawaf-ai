package httpapi

import (
	"encoding/json"
	"net/http"
	"strconv"
	"time"

	"github.com/google/uuid"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

const (
	defaultAuditPage = 50
	maxAuditPage     = 200
)

type auditRowJSON struct {
	ID         int64           `json:"id"`
	At         time.Time       `json:"at"`
	SiteID     string          `json:"site_id,omitempty"`
	ActorType  string          `json:"actor_type"`
	ActorLabel string          `json:"actor_label"`
	Action     string          `json:"action"`
	Resource   string          `json:"resource"`
	Details    json.RawMessage `json:"details"`
}

// handleAuditList: GET /api/v1/audit?action=&site_id=&before_id=&limit= (admin only).
// The audit trail is append-only; this is its only read path and it never edits anything.
func (s *Server) handleAuditList(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
		return
	}
	if s.requireAdmin(w, r) == nil {
		return
	}
	if s.auditReader == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "The audit trail is not available.", nil)
		return
	}
	q := r.URL.Query()
	query := ports.AuditQuery{Action: q.Get("action"), SiteID: q.Get("site_id"), Limit: defaultAuditPage}
	if query.SiteID != "" {
		if _, err := uuid.Parse(query.SiteID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_SITE", "site_id must be a site id.", nil)
			return
		}
	}
	if len(query.Action) > 100 {
		s.writeError(w, http.StatusBadRequest, "INVALID_ACTION", "Unknown action filter.", nil)
		return
	}
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > maxAuditPage {
			s.writeError(w, http.StatusBadRequest, "INVALID_LIMIT", "limit must be 1 to "+strconv.Itoa(maxAuditPage)+".", nil)
			return
		}
		query.Limit = n
	}
	if v := q.Get("before_id"); v != "" {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil || n < 1 {
			s.writeError(w, http.StatusBadRequest, "INVALID_CURSOR", "before_id must be a positive number.", nil)
			return
		}
		query.BeforeID = n
	}
	rows, err := s.auditReader.ListAudit(r.Context(), query)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The audit trail could not be read.", err)
		return
	}
	out := make([]auditRowJSON, 0, len(rows))
	for _, row := range rows {
		details := json.RawMessage(row.DetailsJSON)
		if !json.Valid(details) {
			details = json.RawMessage("{}")
		}
		out = append(out, auditRowJSON{ID: row.ID, At: row.At.UTC(), SiteID: row.SiteID, ActorType: row.ActorType,
			ActorLabel: row.ActorLabel, Action: row.Action, Resource: row.Resource, Details: details})
	}
	next := int64(0)
	if len(rows) == query.Limit {
		next = rows[len(rows)-1].ID
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"entries": out, "next_before_id": next})
}

// handleSecuritySummary: GET /api/v1/security/summary (admin only). Real counters only: sign-ins from the
// audit trail, account states from the accounts table, and the lockout rule the server enforces.
func (s *Server) handleSecuritySummary(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
		return
	}
	if s.requireAdmin(w, r) == nil {
		return
	}
	if s.auditReader == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Security data is not available.", nil)
		return
	}
	sum, err := s.auditReader.SecuritySummary(r.Context())
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Security data could not be read.", err)
		return
	}
	var lastFailure interface{}
	if sum.LastLoginFailureAt != nil {
		lastFailure = sum.LastLoginFailureAt.UTC()
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"window_hours":          24,
		"login_success":         sum.LoginSuccess24h,
		"login_failure":         sum.LoginFailure24h,
		"refresh_token_reuse":   sum.TokenReuse24h,
		"last_login_failure_at": lastFailure,
		"accounts": map[string]int{
			"active": sum.ActiveAccounts, "admins": sum.AdminAccounts, "disabled": sum.DisabledAccounts, "locked_now": sum.LockedAccounts,
		},
		"audit_write_failures": s.AuditFailureCount(),
		"policy": map[string]int{
			"lockout_after_failed_logins": ports.LockoutAfterFailedLogins, "lockout_minutes": ports.LockoutMinutes,
		},
	})
}
