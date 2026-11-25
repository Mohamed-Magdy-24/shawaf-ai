package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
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
