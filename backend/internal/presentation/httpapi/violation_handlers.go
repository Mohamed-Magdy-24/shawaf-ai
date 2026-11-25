package httpapi

import (
	"encoding/json"
	"errors"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"
)

// handleViolations handles GET /api/v1/violations and POST /api/v1/violations
func (s *Server) handleViolations(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		s.handleListViolations(w, r)
	case http.MethodPost:
		s.handleCreateViolation(w, r)
	default:
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
	}
}

// handleListViolations returns filtered violations
func (s *Server) handleListViolations(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	targetSites, err := s.resolveRequestedSites(r, siteID)
	if err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	if s.violations == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data":  []Violation{},
			"total": 0,
		})
		return
	}

	ctx := r.Context()

	statusFilter := r.URL.Query().Get("status")
	typeFilter := r.URL.Query().Get("type")
	personFilter := r.URL.Query().Get("person_id")
	cameraFilter := r.URL.Query().Get("camera_id")

	// date=YYYY-MM-DD limits the list to one calendar day in the site's own timezone.
	dateFilter := r.URL.Query().Get("date")
	if !validDateParam(dateFilter) {
		s.writeError(w, http.StatusBadRequest, "INVALID_DATE", "Use a date like 2026-11-25.", nil)
		return
	}

	results := []Violation{}

	for _, sid := range targetSites {
		f := ports.ViolationFilter{Status: statusFilter, Type: typeFilter, CameraID: cameraFilter, PersonID: personFilter}
		if dateFilter != "" {
			day, _ := time.ParseInLocation("2006-01-02", dateFilter, s.siteLocation(ctx, sid))
			f.DayStart, f.DayEnd = day, day.AddDate(0, 0, 1)
		}
		recs, queryErr := s.violations.ListViolations(ctx, sid, f)
		if queryErr != nil {
			s.writeError(w, 500, "QUERY_FAILED", "failed to read persisted analytics data", nil)
			return
		}
		for _, rec := range recs {
			v := violationFromRecord(rec)
			if rec.IncidentID != nil {
				v.IncidentID = rec.IncidentID
			}
			results = append(results, v)
		}
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data":  results,
		"total": len(results),
	})
}

// handleCreateViolation handles POST /api/v1/violations
func (s *Server) handleCreateViolation(w http.ResponseWriter, r *http.Request) {
	if s.violations == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database connection unavailable", nil)
		return
	}

	var req struct {
		SiteID       string  `json:"site_id"`
		CameraID     string  `json:"camera_id"`
		PersonID     *string `json:"person_id"`
		Type         string  `json:"type"`
		SnapshotPath string  `json:"snapshot_path"`
		Status       string  `json:"status"`
		Notes        string  `json:"notes"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", err.Error(), nil)
		return
	}

	if req.SiteID == "" || req.CameraID == "" || req.Type == "" {
		s.writeError(w, http.StatusBadRequest, "MISSING_REQUIRED_FIELDS", "site_id, camera_id, and type are required", nil)
		return
	}

	if err := s.AuthorizeSiteAccess(r, req.SiteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	// Violations are produced by the detection pipeline. A hand-made record is an admin-only
	// tool and always starts as NEW: an operator must not be able to file an already "RESOLVED"
	// incident or invent one for a camera that does not exist.
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only an administrator can record a violation by hand.", nil)
		return
	}
	status := strings.ToUpper(strings.TrimSpace(req.Status))
	if status == "" {
		status = "NEW"
	}
	if status != "NEW" {
		s.writeError(w, http.StatusBadRequest, "INVALID_STATUS", "A new violation always starts as NEW.", nil)
		return
	}
	if len(req.CameraID) > 100 || len(req.Type) > 100 || len(req.SnapshotPath) > 255 || len(req.Notes) > maxNoteLen ||
		(req.PersonID != nil && len(*req.PersonID) > 100) {
		s.writeError(w, http.StatusBadRequest, "FIELD_TOO_LONG", "One of the fields is longer than allowed.", nil)
		return
	}
	if sp := req.SnapshotPath; sp != "" && (strings.Contains(sp, "..") || strings.HasPrefix(sp, "/") || strings.Contains(sp, "\\")) {
		s.writeError(w, http.StatusBadRequest, "INVALID_SNAPSHOT_PATH", "The snapshot path must be relative to the site's evidence folder.", nil)
		return
	}

	newID := uuid.New().String()
	now := time.Now().UTC()

	err := s.violations.CreateViolation(r.Context(), ports.NewViolation{ID: newID, SiteID: req.SiteID, CameraID: req.CameraID,
		PersonID: req.PersonID, Type: req.Type, SnapshotPath: req.SnapshotPath, Status: status, Notes: req.Notes, CreatedAt: now})

	if errors.Is(err, ports.ErrUnknownCamera) {
		s.writeError(w, http.StatusBadRequest, "UNKNOWN_CAMERA", "That camera is not registered for this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The record could not be saved.", err)
		return
	}

	createdAtStr := now.Format(time.RFC3339)
	resp := Violation{
		ID:           newID,
		PersonID:     req.PersonID,
		CameraID:     req.CameraID,
		SiteID:       req.SiteID,
		Type:         req.Type,
		SnapshotPath: req.SnapshotPath,
		Status:       status,
		Notes:        req.Notes,
		CreatedAt:    createdAtStr,
		UpdatedAt:    createdAtStr,
	}

	s.writeJSON(w, http.StatusCreated, resp)
}
