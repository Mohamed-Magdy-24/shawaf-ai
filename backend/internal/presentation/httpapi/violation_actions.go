package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// handleViolationItemSubRoutes routes /api/v1/violations/{id}/...
func (s *Server) handleViolationItemSubRoutes(w http.ResponseWriter, r *http.Request) {
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	// e.g. ["api", "v1", "violations", "{id}", "acknowledge"]
	if len(parts) < 4 {
		s.writeError(w, http.StatusBadRequest, "INVALID_PATH", "violation id required", nil)
		return
	}
	violationID := parts[3]
	action := ""
	if len(parts) >= 5 {
		action = parts[4]
	}

	if action == "snapshot" {
		s.handleViolationSnapshot(w, r, violationID)
		return
	}
	if action == "clip" {
		s.handleViolationClip(w, r, violationID)
		return
	}
	if action == "media-ticket" {
		s.handleMediaTicketMint(w, r, violationID)
		return
	}
	switch action {
	case "feedback":
		s.handleViolationFeedback(w, r, violationID)
	case "acknowledge":
		s.transitionViolation(w, r, violationID, "ACKNOWLEDGED")
	case "resolve":
		s.transitionViolation(w, r, violationID, "RESOLVED")
	case "dismiss", "false_positive":
		s.transitionViolation(w, r, violationID, "FALSE_POSITIVE")
	case "action":
		var body struct {
			Action string `json:"action"`
			Notes  string `json:"notes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			s.writeError(w, 400, "INVALID_JSON", "invalid action payload", nil)
			return
		}
		targetStatus := "ACKNOWLEDGED"
		if !strings.EqualFold(body.Action, "ACKNOWLEDGE") && !strings.EqualFold(body.Action, "ESCALATE") && !strings.EqualFold(body.Action, "RESOLVE") && !strings.EqualFold(body.Action, "FALSE_POSITIVE") && !strings.EqualFold(body.Action, "DISMISS") {
			s.writeError(w, 400, "INVALID_ACTION", "unsupported action", nil)
			return
		}
		if strings.EqualFold(body.Action, "RESOLVE") {
			targetStatus = "RESOLVED"
		} else if strings.EqualFold(body.Action, "FALSE_POSITIVE") || strings.EqualFold(body.Action, "DISMISS") {
			targetStatus = "FALSE_POSITIVE"
		}
		r.Body = io.NopCloser(strings.NewReader(string(mustJSON(map[string]string{"notes": body.Notes}))))
		s.transitionViolation(w, r, violationID, targetStatus)
	case "":
		if r.Method == http.MethodGet {
			s.handleGetViolation(w, r, violationID)
		} else if r.Method == http.MethodPatch || r.Method == http.MethodPut {
			var body struct {
				Status string `json:"status"`
				Notes  string `json:"notes"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			if body.Status != "" {
				r.Body = io.NopCloser(strings.NewReader(string(mustJSON(map[string]string{"notes": body.Notes}))))
				s.transitionViolation(w, r, violationID, body.Status)
			} else {
				s.handleGetViolation(w, r, violationID)
			}
		} else {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown violation sub-action", nil)
	}
}

// handleSiteViolationAction routes /api/v1/sites/{site_id}/violations/{id}/{action}
func (s *Server) handleSiteViolationAction(w http.ResponseWriter, r *http.Request, siteID, violationID, action string) {
	if violationID == "clean" && action == "" {
		s.handleCleanViolations(w, r, siteID)
		return
	}
	if action == "" && r.Method == http.MethodDelete {
		s.handleDeleteViolation(w, r, siteID, violationID)
		return
	}
	switch action {
	case "feedback":
		s.handleViolationFeedback(w, r, violationID)
	case "acknowledge":
		s.transitionViolation(w, r, violationID, "ACKNOWLEDGED")
	case "resolve":
		s.transitionViolation(w, r, violationID, "RESOLVED")
	case "dismiss", "false_positive":
		s.transitionViolation(w, r, violationID, "FALSE_POSITIVE")
	case "":
		if r.Method == http.MethodGet {
			s.handleGetViolation(w, r, violationID)
		} else {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown action", nil)
	}
}

// handleGetViolation retrieves a single violation by ID
func (s *Server) handleGetViolation(w http.ResponseWriter, r *http.Request, violationID string) {
	if s.violations == nil {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
		return
	}

	ctx := r.Context()
	for _, sid := range s.violationLookupSites(r) {
		rec, found := s.violations.FindViolation(ctx, sid, violationID)
		if !found {
			continue
		}
		// Check AuthorizeSiteAccess for the target site BEFORE returning data (Part 1 requirement)
		if err := s.AuthorizeSiteAccess(r, sid); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
			return
		}
		s.writeJSON(w, http.StatusOK, violationFromRecord(rec))
		return
	}

	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}

func violationFromRecord(rec ports.ViolationRecord) Violation {
	ts := func(t *time.Time) *string {
		if t == nil {
			return nil
		}
		v := t.UTC().Format(time.RFC3339)
		return &v
	}
	return Violation{
		ID: rec.ID, PersonID: rec.PersonID, CameraID: rec.CameraID, CameraName: rec.CameraName,
		SiteID: rec.SiteID, SiteName: rec.SiteName, Type: rec.Type, SnapshotPath: rec.SnapshotPath,
		Status: rec.Status, Notes: rec.Notes,
		CreatedAt: rec.CreatedAt.UTC().Format(time.RFC3339), UpdatedAt: rec.UpdatedAt.UTC().Format(time.RFC3339),
		AcknowledgedBy: rec.AcknowledgedBy, AcknowledgedAt: ts(rec.AcknowledgedAt),
		ResolvedBy: rec.ResolvedBy, ResolvedAt: ts(rec.ResolvedAt),
		ZoneID: rec.ZoneID, ZoneName: rec.ZoneName, RuleText: rec.RuleText, PersonName: rec.PersonName, Department: rec.Department,
		RoleName: rec.RoleName, RuleCode: rec.RuleCode, IdentityStatus: rec.IdentityStatus, VisitID: rec.VisitID,
	}
}

// transitionViolation executes workflow status transitions (NEW -> ACKNOWLEDGED -> RESOLVED)
func (s *Server) transitionViolation(w http.ResponseWriter, r *http.Request, violationID, newStatus string) {
	if r.Method != http.MethodPost && r.Method != http.MethodPatch && r.Method != http.MethodPut {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "mutation requires POST, PATCH or PUT", nil)
		return
	}
	newStatus = strings.ToUpper(newStatus)
	if newStatus != "ACKNOWLEDGED" && newStatus != "RESOLVED" && newStatus != "FALSE_POSITIVE" {
		s.writeError(w, 400, "INVALID_STATUS", "unsupported violation state", nil)
		return
	}
	if s.violations == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}

	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}

	// Part 1 Item 2: Derive actor exclusively from immutable authenticated operator ID.
	// The JSON actor field must never override it.
	actor := claims.UserID

	var reqBody struct {
		Notes string `json:"notes"`
		Actor string `json:"actor"`
	}
	_ = json.NewDecoder(r.Body).Decode(&reqBody)
	if newStatus == "FALSE_POSITIVE" && len(strings.TrimSpace(reqBody.Notes)) < 10 {
		s.writeError(w, 400, "REASON_REQUIRED", "dismissal requires an audit note of at least 10 characters", nil)
		return
	}
	// reqBody.Actor is strictly ignored to prevent forgery
	if len(reqBody.Notes) > maxNoteLen {
		s.writeError(w, http.StatusBadRequest, "NOTE_TOO_LONG", "Notes can be at most 1000 characters.", nil)
		return
	}

	ctx := r.Context()
	now := time.Now().UTC()

	for _, sid := range s.violationLookupSites(r) {
		if _, found := s.violations.FindViolation(ctx, sid, violationID); !found {
			continue
		}
		// Part 1 Item 2: Check AuthorizeSiteAccess for the target site BEFORE any mutation!
		if err := s.AuthorizeSiteAccess(r, sid); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
			return
		}
		// Authorized: the store runs the mutation under the tenant RLS transaction.
		rec, mutationErr := s.violations.TransitionViolation(ctx, sid, violationID, newStatus, reqBody.Notes, actor, now)
		if mutationErr != nil {
			status := http.StatusInternalServerError
			if errors.Is(mutationErr, domain.ErrInvalidState) {
				status = http.StatusConflict
			}
			s.writeError(w, status, "UPDATE_FAILED", "failed to update violation", nil)
			return
		}
		InvalidateAlertCache(sid)
		s.writeJSON(w, http.StatusOK, violationFromRecord(rec))
		return
	}

	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}
