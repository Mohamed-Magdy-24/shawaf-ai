package httpapi

import (
	"archive/zip"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// maxFeedbackNoteLen matches the CHECK on violation_feedback.note.
const maxFeedbackNoteLen = 500

// maxFeedbackExportRows caps one export so a single request cannot build an unbounded archive.
const maxFeedbackExportRows = 2000

// maxFeedbackExportBytes stops an export once the clean frames added so far reach this size.
const maxFeedbackExportBytes = 512 << 20

type feedbackView struct {
	Verdict   string `json:"verdict"`
	Source    string `json:"source"`
	Note      string `json:"note,omitempty"`
	Actor     string `json:"actor,omitempty"`
	UpdatedAt string `json:"updated_at,omitempty"`
}

// handleViolationFeedback serves GET and POST on /violations/{id}/feedback: the operator's verdict
// on whether the alarm was a real violation.
func (s *Server) handleViolationFeedback(w http.ResponseWriter, r *http.Request, violationID string) {
	if r.Method != http.MethodGet && r.Method != http.MethodPost && r.Method != http.MethodPut {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		return
	}
	if _, err := uuid.Parse(violationID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The violation id is not valid.", nil)
		return
	}
	if s.violations == nil || s.feedback == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	ctx := r.Context()
	for _, sid := range s.violationLookupSites(r) {
		rec, found := s.violations.FindViolation(ctx, sid, violationID)
		if !found {
			continue
		}
		if r.Method == http.MethodGet {
			fb, has, err := s.feedback.GetViolationFeedback(ctx, sid, violationID)
			if err != nil {
				s.fail(w, http.StatusInternalServerError, "Could not read the verdict.", err)
				return
			}
			s.writeJSON(w, http.StatusOK, effectiveFeedback(fb, has, rec.Status))
			return
		}
		var body struct {
			Verdict string `json:"verdict"`
			Note    string `json:"note"`
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 8<<10)).Decode(&body); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
			return
		}
		verdict := strings.ToLower(strings.TrimSpace(body.Verdict))
		if verdict != ports.FeedbackCorrect && verdict != ports.FeedbackWrong {
			s.writeError(w, http.StatusBadRequest, "INVALID_VERDICT", "The verdict must be \"correct\" or \"wrong\".", nil)
			return
		}
		note := strings.TrimSpace(body.Note)
		if len([]rune(note)) > maxFeedbackNoteLen {
			s.writeError(w, http.StatusBadRequest, "NOTE_TOO_LONG", "The note can be at most 500 characters.", nil)
			return
		}
		fb, err := s.feedback.SetViolationFeedback(ctx, sid, violationID, verdict, note, claims.UserID, time.Now().UTC())
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not save the verdict.", err)
			return
		}
		s.LogAuditAction(ctx, sid, claims.UserID, "VIOLATION_FEEDBACK", "violations", map[string]interface{}{
			"violation_id": violationID, "verdict": verdict, "operator": claims.FullName,
		})
		s.writeJSON(w, http.StatusOK, effectiveFeedback(fb, true, rec.Status))
		return
	}
	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}

// effectiveFeedback is what the operator sees: their own verdict, or "wrong" for a dismissed alarm.
func effectiveFeedback(fb ports.ViolationFeedback, has bool, status string) feedbackView {
	switch {
	case has:
		return feedbackView{Verdict: fb.Verdict, Source: ports.FeedbackFromOperator, Note: fb.Note, Actor: fb.Actor,
			UpdatedAt: fb.UpdatedAt.UTC().Format(time.RFC3339)}
	case strings.EqualFold(status, "FALSE_POSITIVE"):
		return feedbackView{Verdict: ports.FeedbackWrong, Source: ports.FeedbackFromDismiss}
	}
	return feedbackView{}
}

// handleFeedbackAdmin routes /sites/{site}/feedback/{summary|export}.
func (s *Server) handleFeedbackAdmin(w http.ResponseWriter, r *http.Request, siteID, sub string) {
	if r.Method != http.MethodGet {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if s.feedback == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	switch sub {
	case "summary":
		s.handleFeedbackSummary(w, r, siteID)
	case "export":
		if s.requireAdmin(w, r) == nil {
			return
		}
		s.handleFeedbackExport(w, r, siteID)
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown feedback resource", nil)
	}
}

func parseSince(r *http.Request) (time.Time, bool) {
	v := r.URL.Query().Get("since")
	if v == "" {
		return time.Time{}, true
	}
	t, err := time.Parse(time.RFC3339, v)
	return t, err == nil
}

func (s *Server) handleFeedbackSummary(w http.ResponseWriter, r *http.Request, siteID string) {
	since, ok := parseSince(r)
	if !ok {
		s.writeError(w, http.StatusBadRequest, "INVALID_SINCE", "since must be an RFC 3339 time.", nil)
		return
	}
	stats, err := s.feedback.FeedbackSummary(r.Context(), siteID, since)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the verdict summary.", err)
		return
	}
	type row struct {
		Type     string   `json:"type"`
		Correct  int      `json:"correct"`
		Wrong    int      `json:"wrong"`
		Reviewed int      `json:"reviewed"`
		Total    int      `json:"total"`
		Accuracy *float64 `json:"accuracy"`
	}
	out := make([]row, 0, len(stats))
	for _, st := range stats {
		x := row{Type: st.Type, Correct: st.Correct, Wrong: st.Wrong, Reviewed: st.Reviewed, Total: st.Total}
		if st.Reviewed > 0 {
			a := float64(st.Correct) / float64(st.Reviewed)
			x.Accuracy = &a
		}
		out = append(out, x)
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"site_id": siteID, "types": out})
}

type feedbackManifestEntry struct {
	ViolationID string   `json:"violation_id"`
	Type        string   `json:"type"`
	Verdict     string   `json:"verdict"`
	Source      string   `json:"source"`
	Uncertain   bool     `json:"uncertain"`
	Confidence  *float32 `json:"confidence"`
	CameraID    string   `json:"camera_id"`
	CreatedAt   string   `json:"created_at"`
	Image       string   `json:"image"`
}

// handleFeedbackExport streams a zip of clean frames and a manifest of verdicts for retraining.
// Alarms from before the worker stored clean frames have none and are counted in "skipped".
func (s *Server) handleFeedbackExport(w http.ResponseWriter, r *http.Request, siteID string) {
	q := r.URL.Query()
	since, ok := parseSince(r)
	if !ok {
		s.writeError(w, http.StatusBadRequest, "INVALID_SINCE", "since must be an RFC 3339 time.", nil)
		return
	}
	f := ports.FeedbackExportFilter{Since: since, Limit: maxFeedbackExportRows}
	if v := q.Get("uncertain_below"); v != "" {
		c, err := strconv.ParseFloat(v, 32)
		if err != nil || c <= 0 || c > 1 {
			s.writeError(w, http.StatusBadRequest, "INVALID_THRESHOLD", "uncertain_below must be between 0 and 1.", nil)
			return
		}
		c32 := float32(c)
		f.UncertainBelow = &c32
	}
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > maxFeedbackExportRows {
			s.writeError(w, http.StatusBadRequest, "INVALID_LIMIT", "limit is out of range.", nil)
			return
		}
		f.Limit = n
	}
	rows, err := s.feedback.FeedbackExportRows(r.Context(), siteID, f)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not list the verdicts.", err)
		return
	}
	root, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, siteID))
	if err != nil {
		root = ""
	}
	manifest := []feedbackManifestEntry{}
	files := []string{}
	var total int64
	skipped := 0
	for _, row := range rows {
		full, size := s.cleanFrameFile(root, row.SnapshotPath)
		if full == "" || total+size > maxFeedbackExportBytes {
			skipped++
			continue
		}
		total += size
		name := "images/" + safeFileToken(row.ViolationID) + ".jpg"
		manifest = append(manifest, feedbackManifestEntry{ViolationID: row.ViolationID, Type: row.Type, Verdict: row.Verdict,
			Source: row.Source, Uncertain: row.Uncertain, Confidence: row.Confidence, CameraID: row.CameraID,
			CreatedAt: row.CreatedAt.UTC().Format(time.RFC3339), Image: name})
		files = append(files, full)
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", `attachment; filename="feedback-`+safeFileToken(siteID)+`.zip"`)
	w.Header().Set("X-Feedback-Skipped", strconv.Itoa(skipped))
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(evidenceWriteWindow))
	zw := zip.NewWriter(w)
	defer zw.Close()
	if mw, err := zw.Create("manifest.json"); err == nil {
		_ = json.NewEncoder(mw).Encode(map[string]interface{}{"site_id": siteID, "skipped_no_clean_frame": skipped, "items": manifest})
	}
	for i, full := range files {
		src, err := os.Open(full)
		if err != nil {
			continue
		}
		if fw, err := zw.Create(manifest[i].Image); err == nil {
			_, _ = io.Copy(fw, src)
		}
		src.Close()
	}
	if claims := requestClaims(r); claims != nil {
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "FEEDBACK_EXPORT", "violations", map[string]interface{}{
			"exported": len(files), "skipped": skipped, "operator": claims.FullName,
		})
	}
}

// cleanFrameFile resolves the clean frame of a snapshot inside the tenant's evidence folder.
// It returns "" when the file is missing or would leave that folder.
func (s *Server) cleanFrameFile(root, snapshotPath string) (string, int64) {
	rel := filepath.Clean(ports.CleanFramePath(snapshotPath))
	if root == "" || snapshotPath == "" || filepath.IsAbs(rel) || strings.HasPrefix(rel, "..") {
		return "", 0
	}
	full, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, rel))
	if err != nil {
		return "", 0
	}
	if r, err := filepath.Rel(root, full); err != nil || r == ".." || strings.HasPrefix(r, ".."+string(os.PathSeparator)) {
		return "", 0
	}
	st, err := os.Stat(full)
	if err != nil || !st.Mode().IsRegular() {
		return "", 0
	}
	return full, st.Size()
}
