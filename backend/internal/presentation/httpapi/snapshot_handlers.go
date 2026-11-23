package httpapi

import (
	"database/sql"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

// Serve only a persisted violation's evidence, never a caller-selected file path.
func (s *Server) handleViolationSnapshot(w http.ResponseWriter, r *http.Request, id string) {
	if r.Method != http.MethodGet {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if s.db == nil {
		s.writeError(w, 503, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil {
		s.writeError(w, 403, "FORBIDDEN", "site access denied", nil)
		return
	}
	sites := claims.SiteIDs
	if claims.Role == "corp_admin" || claims.Role == "admin" || claims.Role == "senior_management" {
		sites = s.getActiveSiteIDs(r.Context())
	}
	var err error

	for _, site := range sites {
		var path string
		err = s.withSiteTx(r.Context(), site, func(tx *sql.Tx) error {
			return tx.QueryRowContext(r.Context(), `SELECT snapshot_path FROM violations WHERE id=$1 AND site_id=$2`, id, site).Scan(&path)
		})
		if err == sql.ErrNoRows {
			continue
		}
		if err != nil {
			s.writeError(w, 500, "QUERY_FAILED", "snapshot lookup failed", nil)
			return
		}
		// Canonicalize symlinks and verify the file stays within this tenant's folder.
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
		w.Header().Set("Cache-Control", "private, no-store")
		http.ServeFile(w, r, full)
		return
	}
	http.NotFound(w, r)
}
