package httpapi

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// cleanConfirmWord must be sent by the client to clean a whole section. It stops a stray request
// (or a script that only knows the URL) from emptying the site's violations.
const cleanConfirmWord = "DELETE"

// adminForClean returns the signed-in administrator, or writes the refusal. Cleaning removes
// evidence for good, so only the IT admin may do it.
func (s *Server) adminForClean(w http.ResponseWriter, r *http.Request) *UserClaims {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "Sign in again.", nil)
		return nil
	}
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only the IT admin can delete violations and their evidence.", nil)
		return nil
	}
	if s.cleaner == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "The violation store is unavailable.", nil)
		return nil
	}
	return claims
}

// handleDeleteViolation: DELETE /api/v1/sites/{site}/violations/{id}
func (s *Server) handleDeleteViolation(w http.ResponseWriter, r *http.Request, siteID, violationID string) {
	claims := s.adminForClean(w, r)
	if claims == nil {
		return
	}
	if _, err := uuid.Parse(violationID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_VIOLATION_ID", "The violation id is not valid.", nil)
		return
	}
	out, found, err := s.cleaner.DeleteViolation(r.Context(), siteID, violationID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The violation could not be deleted.", err)
		return
	}
	if !found {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "That violation does not exist in this site.", nil)
		return
	}
	removed, failed := s.removeEvidenceFiles(siteID, out.Files)
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "VIOLATION_DELETED", violationID, map[string]interface{}{
		"violation_id": violationID, "events": out.Events, "incidents": out.Incidents,
		"files_removed": removed, "files_failed": failed, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, cleanResponse(out, removed, failed))
}

// handleCleanViolations: POST /api/v1/sites/{site}/violations/clean
// Body: {"confirm":"DELETE"} for all, or {"confirm":"DELETE","older_than_days":7}.
func (s *Server) handleCleanViolations(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Use POST.", nil)
		return
	}
	claims := s.adminForClean(w, r)
	if claims == nil {
		return
	}
	var req struct {
		Confirm       string `json:"confirm"`
		OlderThanDays *int   `json:"older_than_days"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_PAYLOAD", "Send {\"confirm\":\"DELETE\"}.", nil)
		return
	}
	if req.Confirm != cleanConfirmWord {
		s.writeError(w, http.StatusBadRequest, "CONFIRMATION_REQUIRED", "Confirmation is missing. Nothing was deleted.", nil)
		return
	}
	var olderThan time.Time
	if req.OlderThanDays != nil {
		if *req.OlderThanDays < 1 || *req.OlderThanDays > 3650 {
			s.writeError(w, http.StatusBadRequest, "INVALID_AGE", "older_than_days must be from 1 to 3650.", nil)
			return
		}
		olderThan = time.Now().Add(-time.Duration(*req.OlderThanDays) * 24 * time.Hour)
	}
	out, err := s.cleaner.CleanViolations(r.Context(), siteID, olderThan)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The violations could not be cleaned.", err)
		return
	}
	removed, failed := s.removeEvidenceFiles(siteID, out.Files)
	details := map[string]interface{}{
		"violations": out.Violations, "events": out.Events, "incidents": out.Incidents,
		"files_removed": removed, "files_failed": failed, "operator": claims.FullName,
	}
	if req.OlderThanDays != nil {
		details["older_than_days"] = *req.OlderThanDays
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "VIOLATIONS_CLEANED", "violations", details)
	s.writeJSON(w, http.StatusOK, cleanResponse(out, removed, failed))
}

func cleanResponse(out ports.CleanedEvidence, removed, failed int) map[string]interface{} {
	return map[string]interface{}{
		"ok": true, "violations": out.Violations, "events": out.Events, "incidents": out.Incidents,
		"files_removed": removed, "files_failed": failed,
	}
}

// removeEvidenceFiles deletes evidence files from disk. Every path is resolved inside the site's own
// evidence folder (symlinks followed, absolute and ".." paths refused). A file that is already gone
// is not a failure. It returns how many files were removed and how many could not be.
func (s *Server) removeEvidenceFiles(siteID string, rels []string) (removed, failed int) {
	root, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, siteID))
	if err != nil {
		return 0, 0
	}
	seen := map[string]bool{}
	for _, rel := range rels {
		clean := filepath.Clean(rel)
		if rel == "" || filepath.IsAbs(clean) || clean == ".." || strings.HasPrefix(clean, ".."+string(os.PathSeparator)) || seen[clean] {
			continue
		}
		seen[clean] = true
		full, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, clean))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			failed++
			continue
		}
		inside, err := filepath.Rel(root, full)
		if err != nil || inside == ".." || strings.HasPrefix(inside, ".."+string(os.PathSeparator)) {
			failed++
			continue
		}
		if err := os.Remove(full); err != nil {
			if !errors.Is(err, os.ErrNotExist) {
				failed++
			}
			continue
		}
		removed++
	}
	return removed, failed
}
