package httpapi

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"time"
)

const maxRetentionDays = 3650

// handleRetention: GET /api/v1/sites/{site}/retention and PUT (admin only).
// {"evidence_days": N}: violations (with snapshots, clips and events) older than N days are
// deleted by the hourly sweep. 0 keeps everything until an admin cleans it by hand.
func (s *Server) handleRetention(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.retention == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Retention is not available.", nil)
		return
	}
	switch r.Method {
	case http.MethodGet:
		days, err := s.retention.GetEvidenceDays(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not read the retention setting.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"evidence_days": days, "max_days": maxRetentionDays})
	case http.MethodPut:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		var in struct {
			EvidenceDays *int `json:"evidence_days"`
		}
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024))
		dec.DisallowUnknownFields()
		if dec.Decode(&in) != nil || in.EvidenceDays == nil || *in.EvidenceDays < 0 || *in.EvidenceDays > maxRetentionDays {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send evidence_days from 0 (keep everything) to 3650.", nil)
			return
		}
		if err := s.retention.SetEvidenceDays(r.Context(), siteID, *in.EvidenceDays); err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not save the retention setting.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "RETENTION_CHANGED", "retention", map[string]interface{}{"evidence_days": *in.EvidenceDays})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"evidence_days": *in.EvidenceDays, "max_days": maxRetentionDays})
	default:
		w.Header().Set("Allow", "GET, PUT")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

// StartRetentionSweeper deletes, once per interval, the violations older than each site's retention.
// A site with no setting (or 0) keeps everything. Failures are logged and retried next time.
func (s *Server) StartRetentionSweeper(ctx context.Context, every time.Duration) {
	if s.retention == nil || s.cleaner == nil {
		return
	}
	go func() {
		t := time.NewTicker(every)
		defer t.Stop()
		for {
			s.SweepRetention(ctx)
			select {
			case <-ctx.Done():
				return
			case <-t.C:
			}
		}
	}()
}

// SweepRetention runs one pass over every active site and returns how many violations it removed.
func (s *Server) SweepRetention(ctx context.Context) int {
	total := 0
	for _, site := range s.getActiveSiteIDs(ctx) {
		days, err := s.retention.GetEvidenceDays(ctx, site)
		if err != nil || days <= 0 {
			continue
		}
		out, err := s.cleaner.CleanViolations(ctx, site, time.Now().Add(-time.Duration(days)*24*time.Hour))
		if err != nil {
			log.Printf("[Retention] site=%s clean failed: %v", site, err)
			continue
		}
		removed, failed := s.removeEvidenceFiles(site, out.Files)
		if out.Violations > 0 || failed > 0 {
			log.Printf("[Retention] site=%s removed %d violations and %d files (%d files could not be removed)", site, out.Violations, removed, failed)
			s.LogAuditAction(ctx, site, "retention-sweeper", "RETENTION_SWEPT", "violations", map[string]interface{}{"older_than_days": days, "violations": out.Violations, "files_removed": removed, "files_failed": failed})
		}
		total += out.Violations
	}
	return total
}
