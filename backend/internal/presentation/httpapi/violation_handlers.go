package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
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

	if s.db == nil {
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
		queryErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			query := `SELECT v.id, v.person_id, v.camera_id, COALESCE(c.name, v.camera_id) as cam_name,
				v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
				v.type, v.snapshot_path, v.status, v.notes, v.created_at, v.updated_at,
				v.acknowledged_by, v.acknowledged_at, v.resolved_by, v.resolved_at, v.incident_id::text
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				WHERE v.site_id = $1`

			var args []interface{}
			args = append(args, sid)
			argIdx := 2

			if statusFilter != "" && statusFilter != "ALL" {
				query += fmt.Sprintf(" AND UPPER(v.status) = UPPER($%d)", argIdx)
				args = append(args, statusFilter)
				argIdx++
			}
			if typeFilter != "" && typeFilter != "ALL" {
				query += fmt.Sprintf(" AND v.type = $%d", argIdx)
				args = append(args, typeFilter)
				argIdx++
			}
			if cameraFilter != "" {
				query += fmt.Sprintf(" AND v.camera_id = $%d", argIdx)
				args = append(args, cameraFilter)
				argIdx++
			}
			if personFilter != "" {
				if personFilter == "unidentified" {
					query += " AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')"
				} else {
					query += fmt.Sprintf(" AND v.person_id = $%d", argIdx)
					args = append(args, personFilter)
					argIdx++
				}
			}

			if dateFilter != "" {
				loc := s.siteLocation(ctx, sid)
				day, _ := time.ParseInLocation("2006-01-02", dateFilter, loc)
				query += fmt.Sprintf(" AND v.created_at >= $%d AND v.created_at < $%d", argIdx, argIdx+1)
				args = append(args, day, day.AddDate(0, 0, 1))
				argIdx += 2
			}

			query += " ORDER BY v.created_at DESC LIMIT 500"

			rows, err := tx.QueryContext(ctx, query, args...)
			if err != nil {
				return err
			}
			defer rows.Close()

			for rows.Next() {
				var v Violation
				var pID, ackBy, resBy, incID sql.NullString
				var ackAt, resAt sql.NullTime
				var cAt, uAt time.Time

				if err := rows.Scan(
					&v.ID, &pID, &v.CameraID, &v.CameraName, &v.SiteID, &v.SiteName,
					&v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
					&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt, &incID,
				); err != nil {
					continue
				}

				if incID.Valid {
					v.IncidentID = &incID.String
				}
				if pID.Valid {
					v.PersonID = &pID.String
				}
				if ackBy.Valid {
					v.AcknowledgedBy = &ackBy.String
				}
				if ackAt.Valid {
					tStr := ackAt.Time.UTC().Format(time.RFC3339)
					v.AcknowledgedAt = &tStr
				}
				if resBy.Valid {
					v.ResolvedBy = &resBy.String
				}
				if resAt.Valid {
					tStr := resAt.Time.UTC().Format(time.RFC3339)
					v.ResolvedAt = &tStr
				}
				v.CreatedAt = cAt.UTC().Format(time.RFC3339)
				v.UpdatedAt = uAt.UTC().Format(time.RFC3339)

				results = append(results, v)
			}
			return nil
		})
		if queryErr != nil {
			s.writeError(w, 500, "QUERY_FAILED", "failed to read persisted analytics data", nil)
			return
		}
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data":  results,
		"total": len(results),
	})
}

// handleCreateViolation handles POST /api/v1/violations
func (s *Server) handleCreateViolation(w http.ResponseWriter, r *http.Request) {
	if s.db == nil {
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

	ctx := r.Context()
	err := s.withSiteTx(ctx, req.SiteID, func(tx *sql.Tx) error {
		var cameraExists bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM cameras WHERE site_id = $1 AND camera_id = $2)`, req.SiteID, req.CameraID).Scan(&cameraExists); err != nil {
			return err
		}
		if !cameraExists {
			return errUnknownCamera
		}
		insertQuery := `INSERT INTO violations 
			(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`
		_, err := tx.ExecContext(ctx, insertQuery, newID, req.PersonID, req.CameraID, req.SiteID, req.Type, req.SnapshotPath, status, req.Notes, now, now)
		return err
	})

	if errors.Is(err, errUnknownCamera) {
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
	switch action {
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
	switch action {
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
	if s.db == nil {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
		return
	}

	ctx := r.Context()
	targetSites := s.violationLookupSites(r)
	for _, sid := range targetSites {
		var v Violation
		var pID, ackBy, resBy sql.NullString
		var ackAt, resAt sql.NullTime
		var cAt, uAt time.Time
		found := false

		_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			query := `SELECT v.id, v.person_id, v.camera_id, COALESCE(c.name, v.camera_id) as cam_name,
				v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
				v.type, v.snapshot_path, v.status, v.notes, v.created_at, v.updated_at,
				v.acknowledged_by, v.acknowledged_at, v.resolved_by, v.resolved_at
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				WHERE v.id = $1`
			err := tx.QueryRowContext(ctx, query, violationID).Scan(
				&v.ID, &pID, &v.CameraID, &v.CameraName, &v.SiteID, &v.SiteName,
				&v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
				&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt,
			)
			if err == nil {
				found = true
			}
			return err
		})

		if found {
			// Check AuthorizeSiteAccess for the target site BEFORE returning data (Part 1 requirement)
			if err := s.AuthorizeSiteAccess(r, sid); err != nil {
				s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
				return
			}

			if pID.Valid {
				v.PersonID = &pID.String
			}
			if ackBy.Valid {
				v.AcknowledgedBy = &ackBy.String
			}
			if ackAt.Valid {
				tStr := ackAt.Time.UTC().Format(time.RFC3339)
				v.AcknowledgedAt = &tStr
			}
			if resBy.Valid {
				v.ResolvedBy = &resBy.String
			}
			if resAt.Valid {
				tStr := resAt.Time.UTC().Format(time.RFC3339)
				v.ResolvedAt = &tStr
			}
			v.CreatedAt = cAt.UTC().Format(time.RFC3339)
			v.UpdatedAt = uAt.UTC().Format(time.RFC3339)

			s.writeJSON(w, http.StatusOK, v)
			return
		}
	}

	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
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
	if s.db == nil {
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
	targetSites := s.violationLookupSites(r)
	now := time.Now().UTC()

	for _, sid := range targetSites {
		var found bool
		var currStatus, currNotes, siteID, camID, vType, snapPath string
		var pID, ackBy, resBy sql.NullString
		var ackAt, resAt sql.NullTime
		var cAt, uAt time.Time

		_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			checkQ := `SELECT id, person_id, camera_id, site_id, type, snapshot_path, status, notes,
				created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at
				FROM violations WHERE id = $1`
			err := tx.QueryRowContext(ctx, checkQ, violationID).Scan(
				&violationID, &pID, &camID, &siteID, &vType, &snapPath, &currStatus, &currNotes,
				&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt,
			)
			if err == nil {
				found = true
			}
			return err
		})

		if found {
			// Part 1 Item 2: Check AuthorizeSiteAccess for the target site BEFORE any mutation!
			if err := s.AuthorizeSiteAccess(r, sid); err != nil {
				s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
				return
			}

			// Authorized: now execute mutation under tenant RLS transaction
			var updatedViolation *Violation
			mutationErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
				// Lock both records in the same order as event-originated actions.
				// The event link includes occurred_at because events are partitioned.
				var eventID sql.NullString
				var eventAt sql.NullTime
				if err := tx.QueryRowContext(ctx, `SELECT event_id, event_occurred_at FROM violations WHERE id=$1`, violationID).Scan(&eventID, &eventAt); err != nil {
					return err
				}
				targetState := domain.EventState(newStatus)
				if newStatus == "FALSE_POSITIVE" {
					targetState = domain.StateDismissed
				}
				if eventID.Valid && eventAt.Valid {
					var event domain.Event
					if err := tx.QueryRowContext(ctx, `SELECT state FROM events WHERE site_id=$1 AND event_id=$2 AND occurred_at=$3 FOR UPDATE`, sid, eventID.String, eventAt.Time).Scan(&event.State); err != nil {
						return err
					}
					if err := event.TransitionTo(targetState, reqBody.Notes); err != nil {
						return err
					}
				}
				if err := tx.QueryRowContext(ctx, `SELECT status, notes FROM violations WHERE id=$1 FOR UPDATE`, violationID).Scan(&currStatus, &currNotes); err != nil {
					return err
				}
				currentState := domain.EventState(currStatus)
				if currStatus == "FALSE_POSITIVE" {
					currentState = domain.StateDismissed
				}
				current := domain.Event{State: currentState}
				if err := current.TransitionTo(targetState, reqBody.Notes); err != nil {
					return err
				}
				notes := currNotes
				if reqBody.Notes != "" {
					if notes != "" {
						notes += " | " + reqBody.Notes
					} else {
						notes = reqBody.Notes
					}
				}

				if newStatus == "ACKNOWLEDGED" {
					updateQ := `UPDATE violations SET status = 'ACKNOWLEDGED', acknowledged_by = $1, acknowledged_at = $2, notes = $3, updated_at = $4 WHERE id = $5`
					if _, err := tx.ExecContext(ctx, updateQ, actor, now, notes, now, violationID); err != nil {
						return err
					}
					ackBy = sql.NullString{String: actor, Valid: true}
					ackAt = sql.NullTime{Time: now, Valid: true}
				} else if newStatus == "RESOLVED" {
					updateQ := `UPDATE violations SET status = 'RESOLVED', resolved_by = $1, resolved_at = $2, notes = $3, updated_at = $4 WHERE id = $5`
					if _, err := tx.ExecContext(ctx, updateQ, actor, now, notes, now, violationID); err != nil {
						return err
					}
					resBy = sql.NullString{String: actor, Valid: true}
					resAt = sql.NullTime{Time: now, Valid: true}
				} else {
					updateQ := `UPDATE violations SET status = $1, notes = $2, updated_at = $3 WHERE id = $4`
					if _, err := tx.ExecContext(ctx, updateQ, newStatus, notes, now, violationID); err != nil {
						return err
					}
				}

				v := &Violation{
					ID:           violationID,
					CameraID:     camID,
					SiteID:       siteID,
					Type:         vType,
					SnapshotPath: snapPath,
					Status:       newStatus,
					Notes:        notes,
					CreatedAt:    cAt.UTC().Format(time.RFC3339),
					UpdatedAt:    now.Format(time.RFC3339),
				}
				if pID.Valid {
					v.PersonID = &pID.String
				}
				if ackBy.Valid {
					v.AcknowledgedBy = &ackBy.String
				}
				if ackAt.Valid {
					tStr := ackAt.Time.UTC().Format(time.RFC3339)
					v.AcknowledgedAt = &tStr
				}
				if resBy.Valid {
					v.ResolvedBy = &resBy.String
				}
				if resAt.Valid {
					tStr := resAt.Time.UTC().Format(time.RFC3339)
					v.ResolvedAt = &tStr
				}
				if eventID.Valid && eventAt.Valid {
					if _, err := tx.ExecContext(ctx, `UPDATE events SET state=$1, dismissed_reason=$2 WHERE site_id=$3 AND event_id=$4 AND occurred_at=$5`, string(targetState), reqBody.Notes, sid, eventID.String, eventAt.Time); err != nil {
						return err
					}
					if _, err := tx.ExecContext(ctx, `INSERT INTO incident_actions (event_id,site_id,user_id,action_type,note) VALUES ($1,$2,$3,$4,$5)`, eventID.String, sid, actor, string(targetState), reqBody.Notes); err != nil {
						return err
					}
				}
				updatedViolation = v
				return nil
			})

			if mutationErr != nil || updatedViolation == nil {
				status := http.StatusInternalServerError
				if errors.Is(mutationErr, domain.ErrInvalidState) {
					status = http.StatusConflict
				}
				s.writeError(w, status, "UPDATE_FAILED", "failed to update violation", nil)
				return
			}

			InvalidateAlertCache(sid)
			s.writeJSON(w, http.StatusOK, updatedViolation)
			return
		}
	}

	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}
