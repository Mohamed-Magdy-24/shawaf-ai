package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/safety"
)

// handleEdgeSafetyRules tells the worker which live rules the site switched on (shared-secret auth).
func (s *Server) handleEdgeSafetyRules(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	site := r.URL.Query().Get("site_id")
	if _, err := uuid.Parse(site); err != nil {
		http.Error(w, `{"error":"invalid query"}`, http.StatusBadRequest)
		return
	}
	enabled := []string{}
	if s.safety != nil {
		on, err := s.safety.EnabledRules(r.Context(), site)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		for _, rule := range safety.Rules {
			if rule.Live && on[rule.Key] {
				enabled = append(enabled, rule.Key)
			}
		}
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"enabled": enabled})
}

// handleEdgeSafetySignal receives one signal from the worker (shared-secret auth). A retry with the same id stores nothing twice.
func (s *Server) handleEdgeSafetySignal(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.safety == nil {
		http.Error(w, `{"error":"safety signals unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		ID           string `json:"id"`
		SiteID       string `json:"site_id"`
		CameraID     string `json:"camera_id"`
		Kind         string `json:"kind"`
		OccurredAtMS int64  `json:"occurred_at_ms"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<10)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	rule, known := safety.Find(req.Kind)
	if _, err := uuid.Parse(req.SiteID); err != nil || req.CameraID == "" || len(req.CameraID) > 100 || !known || !rule.Live {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	id := req.ID
	if _, err := uuid.Parse(id); err != nil {
		id = uuid.NewString()
	}
	when := time.UnixMilli(req.OccurredAtMS)
	if req.OccurredAtMS <= 0 || when.After(time.Now().Add(5*time.Minute)) || when.Before(time.Now().Add(-48*time.Hour)) {
		when = time.Now()
	}
	on, err := s.safety.EnabledRules(r.Context(), req.SiteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if !on[req.Kind] { // the site switched this rule off: nothing is stored
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": false})
		return
	}
	err = s.safety.RecordSignal(r.Context(), req.SiteID, ports.SafetySignal{ID: id, CameraID: req.CameraID, Kind: req.Kind, OccurredAt: when.UTC()})
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"unknown camera"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": true})
}

// handleSafety serves /sites/{id}/safety/rules[/{rule}] and /sites/{id}/safety/signals[/{id}/review].
func (s *Server) handleSafety(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	if s.safety == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Safety rules are not available.", nil)
		return
	}
	switch {
	case len(parts) == 1 && parts[0] == "rules":
		if r.Method != http.MethodGet {
			s.methodNotAllowed(w, "GET")
			return
		}
		on, err := s.safety.EnabledRules(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		out := make([]map[string]interface{}, 0, len(safety.Rules))
		for _, rule := range safety.Rules {
			out = append(out, map[string]interface{}{"key": rule.Key, "title": rule.Title, "status": rule.Status, "note": rule.Note,
				"available": rule.Live, "enabled": rule.Live && on[rule.Key]})
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"rules": out})
	case len(parts) == 2 && parts[0] == "rules":
		if r.Method != http.MethodPut {
			s.methodNotAllowed(w, "PUT")
			return
		}
		if s.requireAdmin(w, r) == nil {
			return
		}
		rule, ok := safety.Find(parts[1])
		var in struct {
			Enabled *bool `json:"enabled"`
		}
		if !ok || json.NewDecoder(io.LimitReader(r.Body, 512)).Decode(&in) != nil || in.Enabled == nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send a known rule and enabled true or false.", nil)
			return
		}
		if !rule.Live && *in.Enabled {
			s.writeError(w, http.StatusConflict, "NOT_AVAILABLE", "This rule cannot be switched on yet: "+rule.Note, nil)
			return
		}
		if err := s.safety.SetRule(r.Context(), siteID, rule.Key, *in.Enabled); errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Site not found.", nil)
			return
		} else if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"key": rule.Key, "enabled": *in.Enabled})
	case len(parts) == 1 && parts[0] == "signals":
		if r.Method != http.MethodGet {
			s.methodNotAllowed(w, "GET")
			return
		}
		status := r.URL.Query().Get("status")
		if status != "" && status != "needs_review" && status != "confirmed" && status != "dismissed" {
			s.writeError(w, http.StatusBadRequest, "INVALID_STATUS", "Status must be needs_review, confirmed or dismissed.", nil)
			return
		}
		limit := 50
		if v := r.URL.Query().Get("limit"); v != "" {
			n, err := strconv.Atoi(v)
			if err != nil || n < 1 || n > 200 {
				s.writeError(w, http.StatusBadRequest, "INVALID_LIMIT", "Limit must be 1 to 200.", nil)
				return
			}
			limit = n
		}
		list, err := s.safety.ListSignals(r.Context(), siteID, status, limit)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		out := make([]map[string]interface{}, 0, len(list))
		for _, x := range list {
			title := x.Kind
			if rule, ok := safety.Find(x.Kind); ok {
				title = rule.Title
			}
			item := map[string]interface{}{"id": x.ID, "camera_id": x.CameraID, "kind": x.Kind, "title": title, "occurred_at": x.OccurredAt.UTC().Format(time.RFC3339), "status": x.Status}
			if x.ReviewedAt != nil {
				item["reviewed_at"] = x.ReviewedAt.UTC().Format(time.RFC3339)
			}
			out = append(out, item)
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"signals": out})
	case len(parts) == 3 && parts[0] == "signals" && parts[2] == "review":
		if r.Method != http.MethodPost {
			s.methodNotAllowed(w, "POST")
			return
		}
		var in struct {
			Status string `json:"status"`
		}
		if _, err := uuid.Parse(parts[1]); err != nil || json.NewDecoder(io.LimitReader(r.Body, 512)).Decode(&in) != nil || (in.Status != "confirmed" && in.Status != "dismissed") {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send status confirmed or dismissed for a valid signal.", nil)
			return
		}
		by := ""
		if c := requestClaims(r); c != nil {
			by = c.UserID
		}
		err := s.safety.ReviewSignal(r.Context(), siteID, parts[1], in.Status, by)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Signal not found.", nil)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"id": parts[1], "status": in.Status})
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Not found.", nil)
	}
}

func (s *Server) methodNotAllowed(w http.ResponseWriter, allow string) {
	w.Header().Set("Allow", allow)
	s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
}
