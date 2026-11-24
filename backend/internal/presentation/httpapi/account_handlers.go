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
		rows, e := s.db.QueryContext(r.Context(), `SELECT id,username,disabled,role='admin' FROM operators ORDER BY username`)
		if e != nil {
			s.writeError(w, 503, "UNAVAILABLE", "Account list unavailable.", nil)
			return
		}
		defer rows.Close()
		result := []map[string]interface{}{}
		for rows.Next() {
			var id, user string
			var disabled, admin bool
			if rows.Scan(&id, &user, &disabled, &admin) != nil {
				continue
			}
			result = append(result, map[string]interface{}{"id": id, "username": user, "disabled": disabled, "is_admin": admin})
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
		err = accounts.Create(r.Context(), s.db, in.Username, in.Password)
	case "reset":
		err = accounts.Reset(r.Context(), s.db, in.ID, in.Password)
	case "disable":
		if in.ID == claims.UserID {
			s.writeError(w, 400, "INPUT", "The IT admin cannot disable their own account.", nil)
			return
		}
		var n int64
		res, e := s.db.ExecContext(r.Context(), `UPDATE operators SET disabled=$1,credential_version=credential_version+1 WHERE id=$2 AND role='operator'`, in.Disabled, in.ID)
		err = e
		if e == nil {
			n, _ = res.RowsAffected()
			if n != 1 {
				err = accounts.ErrUnavailable
			}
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
