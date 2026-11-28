package httpapi

import (
	"encoding/json"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"net/http"
)

// No role field is accepted. New accounts are always ordinary operators.
func (s *Server) handleAccounts(w http.ResponseWriter, r *http.Request) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, 403, "FORBIDDEN", "Only the IT admin can manage accounts.", nil)
		return
	}
	if r.Method == http.MethodGet {
		if s.sessions == nil {
			s.writeError(w, 503, "UNAVAILABLE", "Account list unavailable.", nil)
			return
		}
		ops, e := s.sessions.ListOperators(r.Context())
		if e != nil {
			s.writeError(w, 503, "UNAVAILABLE", "Account list unavailable.", nil)
			return
		}
		result := []map[string]interface{}{}
		for _, o := range ops {
			result = append(result, map[string]interface{}{"id": o.ID, "username": o.Username, "disabled": o.Disabled, "is_admin": o.IsAdmin})
		}
		s.writeJSON(w, 200, map[string]interface{}{"accounts": result})
		return
	}
	if r.Method != http.MethodPost {
		s.writeError(w, 405, "METHOD", "Method not allowed.", nil)
		return
	}
	var in struct {
		Action   string `json:"action"`
		Username string `json:"username"`
		Password string `json:"password"`
		ID       string `json:"id"`
		Disabled bool   `json:"disabled"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4096)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if d.Decode(&in) != nil {
		s.writeError(w, 400, "INPUT", "Invalid account form.", nil)
		return
	}
	var err error
	switch in.Action {
	case "create":
		err = accounts.Create(r.Context(), s.accountStore, in.Username, in.Password)
	case "reset":
		err = accounts.Reset(r.Context(), s.accountStore, in.ID, in.Password)
	case "disable":
		if in.ID == claims.UserID {
			s.writeError(w, 400, "INPUT", "The IT admin cannot disable their own account.", nil)
			return
		}
		if s.sessions == nil {
			err = accounts.ErrUnavailable
			break
		}
		n, e := s.sessions.SetOperatorDisabled(r.Context(), in.ID, in.Disabled)
		err = e
		if e == nil && n != 1 {
			err = accounts.ErrUnavailable
		}
	case "delete":
		if in.ID == claims.UserID || s.sessions == nil {
			s.writeError(w, 400, "INPUT", "This account cannot be deleted.", nil)
			return
		}
		n, e := s.sessions.DeleteOperator(r.Context(), in.ID)
		err = e
		if e == nil && n != 1 {
			err = accounts.ErrUnavailable
		}
	default:
		err = accounts.ErrInput
	}
	if err != nil {
		s.writeError(w, 400, "INPUT", err.Error(), nil)
		return
	}
	s.LogAuditAction(r.Context(), "", claims.UserID, "ACCOUNT_"+in.Action, "operators", map[string]interface{}{"target_id": in.ID, "username": in.Username})
	if s.wsHub != nil && in.ID != "" {
		s.wsHub.DisconnectUser(in.ID)
	}
	s.writeJSON(w, 200, map[string]interface{}{"ok": true})
}
