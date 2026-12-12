package httpapi

import (
	"errors"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Serve only a persisted violation's evidence, never a caller-selected file path.
func (s *Server) handleViolationSnapshot(w http.ResponseWriter, r *http.Request, id string) {
	s.serveViolationEvidence(w, r, id, false)
}

// handleViolationClip serves the video clip recorded for a violation (same folder and name as
// the snapshot, .mp4). Range requests work, so browsers can seek.
func (s *Server) handleViolationClip(w http.ResponseWriter, r *http.Request, id string) {
	s.serveViolationEvidence(w, r, id, true)
}

func (s *Server) serveViolationEvidence(w http.ResponseWriter, r *http.Request, id string, clip bool) {
	if r.Method != http.MethodGet && !(clip && r.Method == http.MethodHead) {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if _, e := uuid.Parse(id); e != nil {
		http.NotFound(w, r)
		return
	}
	// Identity comes from the Bearer claims, or — for media elements, which
	// cannot attach an Authorization header — from a media ticket bound to
	// exactly this asset (see media_ticket.go). A ticket request never falls
	// back to claims, and every ticket failure is the same 404, so the
	// response reveals nothing about which check failed.
	var sites []string
	var actorID, actorName string
	if raw := r.URL.Query().Get(mediaTicketParam); raw != "" {
		kind := mediaKindSnapshot
		if clip {
			kind = mediaKindClip
		}
		t, valid := s.mediaTicketStore().validate(raw)
		if !valid || t.ViolationID != id || t.Kind != kind {
			http.NotFound(w, r)
			return
		}
		sites = []string{t.SiteID}
		actorID = t.UserID
	} else {
		claims, ok := r.Context().Value("user_claims").(*UserClaims)
		if !ok || claims == nil {
			s.writeError(w, 403, "FORBIDDEN", "site access denied", nil)
			return
		}
		sites = claims.SiteIDs
		if claims.Role == "admin" {
			sites = s.getActiveSiteIDs(r.Context())
		}
		actorID, actorName = claims.UserID, claims.FullName
	}
	if s.violations == nil {
		s.writeError(w, 503, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	for _, site := range sites {
		path, err := s.violations.ViolationSnapshotPath(r.Context(), site, id)
		if errors.Is(err, ports.ErrNotFound) {
			continue
		}
		if err != nil {
			s.writeError(w, 500, "QUERY_FAILED", "snapshot lookup failed", nil)
			return
		}
		if clip && path != "" {
			path = strings.TrimSuffix(path, filepath.Ext(path)) + ".mp4"
		}
		kind := "snapshot"
		if clip {
			kind = "clip"
		}
		s.serveStoredEvidence(w, r, site, path, clip, "violation-"+safeFileToken(id)+"-"+kind, func() {
			s.LogAuditAction(r.Context(), site, actorID, "VIOLATION_EVIDENCE_DOWNLOAD", "violations", map[string]interface{}{
				"violation_id": id, "kind": kind, "operator": actorName,
			})
		})
		return
	}
	http.NotFound(w, r)
}

// serveStoredEvidence serves one persisted evidence file, never a
// caller-selected path: the stored path must stay inside the site's
// evidence folder after symlink canonicalization, or the answer is the
// same 404 as a missing file. An explicit ?download=1 is audited via
// onDownload and sent as an attachment; plain viewing is not.
func (s *Server) serveStoredEvidence(w http.ResponseWriter, r *http.Request, site, path string, clip bool, downloadName string, onDownload func()) {
	root, e := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, site))
	if e != nil {
		http.NotFound(w, r)
		return
	}
	clean := filepath.Clean(path)
	if path == "" || filepath.IsAbs(clean) || strings.HasPrefix(clean, "..") {
		http.NotFound(w, r)
		return
	}
	full, e := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, clean))
	if e != nil {
		http.NotFound(w, r)
		return
	}
	rel, e := filepath.Rel(root, full)
	if e != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "private, no-cache")
	if r.Method == http.MethodGet && r.URL.Query().Get("download") == "1" {
		w.Header().Set("Content-Disposition", `attachment; filename="`+downloadName+filepath.Ext(full)+`"`)
		if onDownload != nil {
			onDownload()
		}
	}
	if clip {
		w.Header().Set("Content-Type", "video/mp4")
	}
	// The server's short write limit suits JSON. A clip on a slow link needs longer to finish.
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(evidenceWriteWindow))
	http.ServeFile(w, r, full)
}

// evidenceWriteWindow is how long one snapshot or clip download may take.
const evidenceWriteWindow = 2 * time.Minute

// safeFileToken keeps only characters that are safe inside a filename header.
func safeFileToken(v string) string {
	out := make([]rune, 0, len(v))
	for _, c := range v {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' {
			out = append(out, c)
		}
	}
	if len(out) > 64 {
		out = out[:64]
	}
	return string(out)
}
