package httpapi

import (
	"database/sql"
	"fmt"
	"net/http"
	"strings"
	"time"
)

// handlePersonProfile returns aggregated person violation record & timeline
func (s *Server) handlePersonProfile(w http.ResponseWriter, r *http.Request) {
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	personID := ""
	for i, p := range parts {
		if p == "persons" && i+1 < len(parts) {
			personID = parts[i+1]
			break
		}
	}

	if personID == "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_ARGUMENT", "person_id parameter required", nil)
		return
	}

	siteID := r.URL.Query().Get("site_id")
	targetSites, err := s.resolveRequestedSites(r, siteID)
	if err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	resp := PersonProfileResponse{
		PersonID:            personID,
		FullName:            personID,
		Department:          "Operations",
		PhotoURL:            fmt.Sprintf("/api/v1/persons/%s/avatar.png", personID),
		TotalViolations:     0,
		Violations7Days:     0,
		IsRepeatOffender:    false,
		MostCommonViolation: "NONE",
		SitesSeen:           []string{},
		CamerasSeen:         []string{},
		IncidentHistory:     []map[string]interface{}{},
	}

	if personID == "unidentified" {
		resp.FullName = "Unidentified Personnel"
		resp.Department = "Unassigned / General"
	}

	if s.db == nil {
		s.writeJSON(w, http.StatusOK, resp)
		return
	}

	ctx := r.Context()

	if personID != "unidentified" {
		// Query employee details strictly within authorized targetSites under RLS context
		for _, sid := range targetSites {
			_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
				var fullName, dept, photoPath sql.NullString
				err := tx.QueryRowContext(ctx, "SELECT full_name, department, photo_rel_path FROM employees WHERE employee_id = $1 AND site_id = $2 LIMIT 1", personID, sid).Scan(&fullName, &dept, &photoPath)
				if err == nil {
					if fullName.Valid && fullName.String != "" {
						resp.FullName = fullName.String
					}
					if dept.Valid && dept.String != "" {
						resp.Department = dept.String
					}
					if photoPath.Valid && photoPath.String != "" {
						resp.PhotoURL = photoPath.String
					}
				}
				return err
			})
			if resp.FullName != personID {
				break
			}
		}
	}

	sitesMap := make(map[string]bool)
	camsMap := make(map[string]bool)
	typeMap := make(map[string]int)
	sevenDaysAgo := time.Now().UTC().AddDate(0, 0, -repeatOffenderWindowDays)

	for _, sid := range targetSites {
		_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			baseQuery := `SELECT 
				v.id, v.created_at, v.site_id, COALESCE(s.name, v.site_id::text) as sname,
				v.camera_id, COALESCE(c.name, v.camera_id) as cname,
				v.type, v.status, v.snapshot_path,
				COALESCE(v.resolved_by, v.acknowledged_by, '') as updated_by,
				v.notes
			FROM violations v
			LEFT JOIN sites s ON v.site_id = s.id
			LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
			WHERE v.site_id = $1`

			var rows *sql.Rows
			var err error

			if personID == "unidentified" {
				q := baseQuery + ` AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')
					ORDER BY v.created_at DESC LIMIT 200`
				rows, err = tx.QueryContext(ctx, q, sid)
			} else {
				q := baseQuery + ` AND v.person_id = $2
					ORDER BY v.created_at DESC LIMIT 200`
				rows, err = tx.QueryContext(ctx, q, sid, personID)
			}

			if err != nil {
				return err
			}
			defer rows.Close()

			for rows.Next() {
				var vid, vsid, sname, cid, cname, vtype, st, snap, upBy, notes string
				var cAt time.Time
				if err := rows.Scan(&vid, &cAt, &vsid, &sname, &cid, &cname, &vtype, &st, &snap, &upBy, &notes); err == nil {
					resp.TotalViolations++
					if cAt.After(sevenDaysAgo) {
						resp.Violations7Days++
					}
					sitesMap[sname] = true
					camsMap[cname] = true
					typeMap[vtype]++

					snapURL := snap
					if snap != "" && !strings.HasPrefix(snap, "http") && !strings.HasPrefix(snap, "/") {
						snapURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", vsid, snap)
					}

					resp.IncidentHistory = append(resp.IncidentHistory, map[string]interface{}{
						"event_id":     vid,
						"id":           vid,
						"occurred_at":  cAt.UTC().Format(time.RFC3339),
						"created_at":   cAt.UTC().Format(time.RFC3339),
						"site_id":      vsid,
						"site_name":    sname,
						"camera_id":    cid,
						"camera_name":  cname,
						"type":         vtype,
						"status":       st,
						"snapshot_url": snapURL,
						"updated_by":   upBy,
						"notes":        notes,
					})
				}
			}
			return nil
		})
	}

	resp.IsRepeatOffender = resp.Violations7Days > repeatOffenderThreshold

	for s := range sitesMap {
		resp.SitesSeen = append(resp.SitesSeen, s)
	}
	for c := range camsMap {
		resp.CamerasSeen = append(resp.CamerasSeen, c)
	}

	maxType := ""
	maxCnt := 0
	for t, cnt := range typeMap {
		if cnt > maxCnt {
			maxCnt = cnt
			maxType = t
		}
	}
	if maxType != "" {
		resp.MostCommonViolation = maxType
	}

	s.writeJSON(w, http.StatusOK, resp)
}
