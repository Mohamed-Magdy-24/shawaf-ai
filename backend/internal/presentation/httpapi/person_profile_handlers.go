package httpapi

import (
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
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
		Department:          domain.DepartmentNotSet,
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
		resp.Department = domain.DepartmentNotSet
	}

	if s.persons == nil {
		s.writeJSON(w, http.StatusOK, resp)
		return
	}

	ctx := r.Context()

	known := personID == "unidentified"
	if personID != "unidentified" {
		// Query employee details strictly within authorized targetSites under RLS context
		for _, sid := range targetSites {
			if p, ok := s.persons.FindPerson(ctx, sid, personID); ok {
				known = true
				if p.FullName != "" {
					resp.FullName = p.FullName
				}
				if p.Department != "" {
					resp.Department = p.Department
				}
				if p.PhotoRelPath != "" {
					resp.PhotoURL = p.PhotoRelPath
				}
			}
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
		for _, v := range s.persons.ListPersonViolations(ctx, sid, personID) {
			known = true
			resp.TotalViolations++
			if v.CreatedAt.After(sevenDaysAgo) {
				resp.Violations7Days++
			}
			sitesMap[v.SiteName] = true
			camsMap[v.CameraName] = true
			typeMap[v.Type]++

			snapURL := v.SnapshotPath
			if snapURL != "" && !strings.HasPrefix(snapURL, "http") && !strings.HasPrefix(snapURL, "/") {
				snapURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", v.SiteID, v.SnapshotPath)
			}
			resp.IncidentHistory = append(resp.IncidentHistory, map[string]interface{}{
				"event_id":     v.ID,
				"id":           v.ID,
				"occurred_at":  v.CreatedAt.UTC().Format(time.RFC3339),
				"created_at":   v.CreatedAt.UTC().Format(time.RFC3339),
				"site_id":      v.SiteID,
				"site_name":    v.SiteName,
				"camera_id":    v.CameraID,
				"camera_name":  v.CameraName,
				"type":         v.Type,
				"status":       v.Status,
				"snapshot_url": snapURL,
				"updated_by":   v.UpdatedBy,
				"notes":        v.Notes,
			})
		}
	}

	if !known {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "No such person on your sites.", nil)
		return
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
