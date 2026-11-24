package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain"
)

type alertCacheEntry struct {
	alerts    []*domain.Event
	timestamp time.Time
}

var (
	alertCacheMu sync.RWMutex
	alertCache   = make(map[string]alertCacheEntry)
)

// InvalidateAlertCache purges cached inbox alerts for a site
func InvalidateAlertCache(siteID string) {
	alertCacheMu.Lock()
	delete(alertCache, siteID)
	alertCacheMu.Unlock()
}

func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID == "" {
		http.Error(w, `{"error":"site_id parameter required"}`, http.StatusBadRequest)
		return
	}

	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	events, err := s.repo.GetEvents(r.Context(), siteID, 50, 0)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"events": events})
}

func (s *Server) handleAlertsInbox(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID == "" {
		http.Error(w, `{"error":"site_id parameter required"}`, http.StatusBadRequest)
		return
	}

	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	alertCacheMu.RLock()
	if cached, ok := alertCache[siteID]; ok && time.Since(cached.timestamp) < 500*time.Millisecond {
		alertCacheMu.RUnlock()
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"alerts": cached.alerts})
		return
	}
	alertCacheMu.RUnlock()

	events, err := s.repo.GetEvents(r.Context(), siteID, 100, 0)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}

	var activeAlerts []*domain.Event
	for _, e := range events {
		if e.State == domain.StateNew || e.State == domain.StateAcknowledged {
			activeAlerts = append(activeAlerts, e)
		}
	}
	if activeAlerts == nil {
		activeAlerts = []*domain.Event{}
	}

	alertCacheMu.Lock()
	alertCache[siteID] = alertCacheEntry{alerts: activeAlerts, timestamp: time.Now()}
	alertCacheMu.Unlock()

	s.writeJSON(w, http.StatusOK, map[string]interface{}{"alerts": activeAlerts})
}

func (s *Server) handleAlertAction(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	var req struct {
		SiteID     string `json:"site_id"`
		EventID    string `json:"event_id"`
		Action     string `json:"action"` // ACKNOWLEDGE, DISMISS, RESOLVE, ESCALATE
		Note       string `json:"note"`
		OccurredAt string `json:"occurred_at,omitempty"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}

	// FR-ALT-008: Rejection rule: DISMISS strictly requires a reason
	if req.Action == "DISMISS" && strings.TrimSpace(req.Note) == "" {
		http.Error(w, `{"error":"FR-ALT-008 violation: dismissal strictly requires a valid reason"}`, http.StatusBadRequest)
		return
	}

	var targetState domain.EventState
	switch req.Action {
	case "ACKNOWLEDGE":
		targetState = domain.StateAcknowledged
	case "RESOLVE":
		targetState = domain.StateResolved
	case "DISMISS":
		targetState = domain.StateDismissed
	case "ESCALATE":
		targetState = domain.StateAcknowledged
	default:
		http.Error(w, `{"error":"invalid action; expected ACKNOWLEDGE, RESOLVE, or DISMISS"}`, http.StatusBadRequest)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.UserID == "" {
		http.Error(w, `{"error":"unauthorized: valid operator session required"}`, http.StatusUnauthorized)
		return
	}
	userID := claims.UserID

	if req.SiteID == "" {
		s.writeError(w, http.StatusBadRequest, "BAD_REQUEST", "site_id is required", nil)
		return
	}
	if err := s.AuthorizeSiteAccess(r, req.SiteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	occurredAt := time.Time{}
	if req.OccurredAt != "" {
		t, err := time.Parse(time.RFC3339Nano, req.OccurredAt)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_TIME", "invalid occurred_at", nil)
			return
		}
		occurredAt = t
	}

	if !s.updateIncident(w, r, req.SiteID, req.EventID, occurredAt, targetState, req.Note, userID) {
		return
	}

	InvalidateAlertCache(req.SiteID)

	s.LogAuditAction(r.Context(), req.SiteID, userID, "INCIDENT_MUTATION_"+req.Action, "events", map[string]interface{}{
		"event_id":    req.EventID,
		"operator":    claims.FullName,
		"operator_id": userID,
		"role":        claims.Role,
		"action":      req.Action,
		"note":        req.Note,
	})

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"success":      true,
		"event_id":     req.EventID,
		"new_state":    string(targetState),
		"action_taken": req.Action,
		"operator":     claims.FullName,
		"operator_id":  userID,
	})
}

func (s *Server) handleIncidentAction(w http.ResponseWriter, r *http.Request, siteID, eventID, action string) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.UserID == "" {
		http.Error(w, `{"error":"unauthorized: valid operator session required"}`, http.StatusUnauthorized)
		return
	}
	userID := claims.UserID

	if siteID != "" {
		if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
			return
		}
	}
	operatorName := claims.FullName
	if operatorName == "" {
		operatorName = claims.UserID
	}

	var req struct {
		OperatorID string `json:"operator_id"`
		Reason     string `json:"reason"`
		Note       string `json:"note"`
	}
	if r.Body != nil {
		_ = json.NewDecoder(r.Body).Decode(&req)
	}

	reason := req.Reason
	if reason == "" {
		reason = req.Note
	}

	normAction := strings.ToUpper(action)
	if normAction == "DISMISS" && strings.TrimSpace(reason) == "" {
		http.Error(w, `{"error":"FR-ALT-008 violation: dismissal strictly requires a valid reason"}`, http.StatusBadRequest)
		return
	}

	var targetState domain.EventState
	switch normAction {
	case "ACKNOWLEDGE":
		targetState = domain.StateAcknowledged
	case "RESOLVE":
		targetState = domain.StateResolved
	case "DISMISS":
		targetState = domain.StateDismissed
	case "ESCALATE":
		targetState = domain.StateAcknowledged
	default:
		http.Error(w, `{"error":"invalid action; expected acknowledge, resolve, dismiss, or escalate"}`, http.StatusBadRequest)
		return
	}

	if !s.updateIncident(w, r, siteID, eventID, time.Time{}, targetState, reason, userID) {
		return
	}

	InvalidateAlertCache(siteID)

	s.LogAuditAction(r.Context(), siteID, userID, "INCIDENT_MUTATION_"+normAction, "events", map[string]interface{}{
		"event_id":    eventID,
		"operator":    operatorName,
		"operator_id": userID,
		"role":        claims.Role,
		"action":      normAction,
		"reason":      reason,
	})

	resp := map[string]interface{}{
		"success":      true,
		"event_id":     eventID,
		"status":       string(targetState),
		"new_state":    string(targetState),
		"action_taken": normAction,
		"operator_id":  userID,
	}
	switch targetState {
	case domain.StateAcknowledged:
		resp["acknowledged_by"] = operatorName
	case domain.StateResolved:
		resp["resolved_by"] = operatorName
	case domain.StateDismissed:
		resp["dismissed_by"] = operatorName
		resp["dismissal_reason"] = reason
	}

	s.writeJSON(w, http.StatusOK, resp)
}

func (s *Server) updateIncident(w http.ResponseWriter, r *http.Request, siteID, eventID string, occurredAt time.Time, state domain.EventState, reason, actor string) bool {
	if s.repo == nil {
		s.writeError(w, 503, "DATABASE_UNAVAILABLE", "event repository unavailable", nil)
		return false
	}
	if err := s.repo.UpdateEventState(r.Context(), siteID, eventID, occurredAt, state, reason, actor); err != nil {
		code := http.StatusInternalServerError
		if errors.Is(err, sql.ErrNoRows) {
			code = http.StatusNotFound
		}
		if errors.Is(err, domain.ErrInvalidState) {
			code = http.StatusConflict
		}
		s.writeError(w, code, "UPDATE_FAILED", "incident update failed", nil)
		return false
	}
	return true
}
