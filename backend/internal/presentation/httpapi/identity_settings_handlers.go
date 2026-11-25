package httpapi

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

// Identity features are admin switches, both OFF by default. A missing row means off.
type identitySettings struct {
	FaceMatching       bool      `json:"face_matching"`
	CrossCameraLinking bool      `json:"cross_camera_linking"`
	UpdatedBy          string    `json:"updated_by"`
	UpdatedByName      string    `json:"updated_by_name"`
	UpdatedAt          time.Time `json:"updated_at"`
	// Reported by the worker so the page can say why a switch has no effect yet.
	WorkerReady  bool   `json:"worker_ready"`
	WorkerDetail string `json:"worker_detail,omitempty"`
}

func (s *Server) loadIdentitySettings(ctx context.Context, siteID string) (identitySettings, error) {
	var st identitySettings
	err := s.withSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		e := tx.QueryRow(`SELECT face_matching, cross_camera_linking, updated_by, updated_at FROM site_identity_settings WHERE site_id=$1`,
			siteID).Scan(&st.FaceMatching, &st.CrossCameraLinking, &st.UpdatedBy, &st.UpdatedAt)
		if e == sql.ErrNoRows {
			return nil
		}
		return e
	})
	return st, err
}

func (s *Server) handleIdentitySettings(w http.ResponseWriter, r *http.Request, siteID string) {
	switch r.Method {
	case http.MethodGet:
		st, err := s.loadIdentitySettings(r.Context(), siteID)
		if err != nil {
			s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not read settings.", nil)
			return
		}
		if st.UpdatedBy != "" && s.db != nil {
			_ = s.db.QueryRowContext(r.Context(), `SELECT COALESCE(NULLIF(display_name,''), username) FROM operators WHERE id::text=$1`, st.UpdatedBy).Scan(&st.UpdatedByName)
		}
		st.WorkerReady, st.WorkerDetail = s.workerFacesReady(r.Context())
		s.writeJSON(w, http.StatusOK, st)
	case http.MethodPut:
		c := s.requireAdmin(w, r)
		if c == nil {
			return
		}
		var in struct {
			FaceMatching       *bool `json:"face_matching"`
			CrossCameraLinking *bool `json:"cross_camera_linking"`
		}
		if json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&in) != nil || in.FaceMatching == nil || in.CrossCameraLinking == nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "face_matching and cross_camera_linking are required booleans.", nil)
			return
		}
		err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
			_, e := tx.Exec(`INSERT INTO site_identity_settings (site_id, face_matching, cross_camera_linking, updated_by, updated_at)
				VALUES ($1,$2,$3,$4,NOW())
				ON CONFLICT (site_id) DO UPDATE SET face_matching=$2, cross_camera_linking=$3, updated_by=$4, updated_at=NOW()`,
				siteID, *in.FaceMatching, *in.CrossCameraLinking, c.UserID)
			return e
		})
		if err != nil {
			s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not save settings.", nil)
			return
		}
		s.syncIdentityToWorker(r.Context(), siteID)
		st, _ := s.loadIdentitySettings(r.Context(), siteID)
		st.WorkerReady, st.WorkerDetail = s.workerFacesReady(r.Context())
		s.writeJSON(w, http.StatusOK, st)
	default:
		w.Header().Set("Allow", "GET, PUT")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

// workerRaw posts raw bytes to the private worker control API.
func (s *Server) workerRaw(ctx context.Context, path string, body []byte) (map[string]interface{}, int) {
	target := strings.TrimRight(os.Getenv("WORKER_CONTROL_URL"), "/")
	token := os.Getenv("WORKER_CONTROL_TOKEN")
	if target == "" || token == "" {
		return map[string]interface{}{"error": "Worker control is not configured"}, 503
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, target+path, bytes.NewReader(body))
	if err != nil {
		return map[string]interface{}{"error": "invalid worker url"}, 503
	}
	req.Header.Set("Authorization", "Bearer "+token)
	client := &http.Client{Timeout: 30 * time.Second, CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return map[string]interface{}{"error": "Worker is unreachable"}, 503
	}
	defer resp.Body.Close()
	var out map[string]interface{}
	if json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&out) != nil {
		return map[string]interface{}{"error": "Invalid worker response"}, 502
	}
	return out, resp.StatusCode
}

func (s *Server) workerFacesReady(ctx context.Context) (bool, string) {
	out, code := s.workerRequest(ctx, http.MethodGet, "/faces/status", nil)
	if code != 200 {
		if m, _ := out["error"].(string); m != "" {
			return false, m
		}
		return false, "worker unavailable"
	}
	ready, _ := out["models_loaded"].(bool)
	d, _ := out["detail"].(string)
	return ready, d
}

// syncIdentityToWorker makes the worker match the saved switches. Off means the worker is told to
// drop its gallery and stop processing faces. On means embeddings are computed for photos that
// lack one and the whole gallery is pushed. Best effort: the worker also asks again on start.
func (s *Server) syncIdentityToWorker(ctx context.Context, siteID string) {
	st, err := s.loadIdentitySettings(ctx, siteID)
	if err != nil {
		return
	}
	payload := map[string]interface{}{"site_id": siteID, "face_matching": st.FaceMatching, "cross_camera_linking": st.CrossCameraLinking}
	if st.FaceMatching {
		payload["employees"] = s.buildGallery(ctx, siteID)
	}
	b, _ := json.Marshal(payload)
	s.workerRaw(ctx, "/faces/settings", b)
}

type photoRow struct {
	id, emp string
	sealed  []byte
	emb     []byte
}

// buildGallery returns employee_id -> embeddings, computing any that are missing through the
// worker. Embeddings are sealed at rest (AAD binds them to site, employee and purpose).
func (s *Server) buildGallery(ctx context.Context, siteID string) map[string][][]float64 {
	out := map[string][][]float64{}
	v, err := s.photoSeal()
	if err != nil {
		return out
	}
	var rows []photoRow
	_ = s.withSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rs, e := tx.Query(`SELECT p.id::text, p.employee_id, p.sealed, p.embedding_sealed FROM employee_photos p
			JOIN employees e ON e.site_id=p.site_id AND e.employee_id=p.employee_id WHERE p.site_id=$1 AND e.is_active`, siteID)
		if e != nil {
			return e
		}
		defer rs.Close()
		for rs.Next() {
			var p photoRow
			if rs.Scan(&p.id, &p.emp, &p.sealed, &p.emb) == nil {
				rows = append(rows, p)
			}
		}
		return rs.Err()
	})
	for _, p := range rows {
		aad := append(photoAAD(siteID, p.emp), []byte("|embedding")...)
		var emb []float64
		if len(p.emb) > 0 {
			if plain, e := v.Open(p.emb, aad); e == nil && json.Unmarshal(plain, &emb) == nil {
				out[p.emp] = append(out[p.emp], emb)
				continue
			}
		}
		raw, e := v.Open(p.sealed, photoAAD(siteID, p.emp))
		if e != nil {
			continue
		}
		res, code := s.workerRaw(ctx, "/faces/embed", raw)
		if code != 200 || res["ok"] != true {
			continue
		}
		list, _ := res["embedding"].([]interface{})
		for _, x := range list {
			f, _ := x.(float64)
			emb = append(emb, f)
		}
		if len(emb) == 0 {
			continue
		}
		plain, _ := json.Marshal(emb)
		if sealed, e := v.Seal(plain, aad); e == nil {
			_ = s.withSiteTx(ctx, siteID, func(tx *sql.Tx) error {
				_, e := tx.Exec(`UPDATE employee_photos SET embedding_sealed=$1 WHERE site_id=$2 AND id=$3::uuid`, sealed, siteID, p.id)
				return e
			})
		}
		out[p.emp] = append(out[p.emp], emb)
	}
	return out
}
