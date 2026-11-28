package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Identity features are admin switches, both OFF by default. A missing row means off.
type identitySettings struct {
	FaceMatching       bool      `json:"face_matching"`
	CrossCameraLinking bool      `json:"cross_camera_linking"`
	ReidWindowSec      int       `json:"reid_window_sec"`
	TrackHoldMs        int       `json:"track_hold_ms"`
	IdTailSec          int       `json:"id_tail_sec"`
	IncidentCapSec     int       `json:"incident_cap_sec"`
	UpdatedBy          string    `json:"updated_by"`
	UpdatedByName      string    `json:"updated_by_name"`
	UpdatedAt          time.Time `json:"updated_at"`
	// Reported by the worker so the page can say why a switch has no effect yet.
	WorkerReady  bool   `json:"worker_ready"`
	WorkerDetail string `json:"worker_detail,omitempty"`
}

func (s *Server) loadIdentitySettings(ctx context.Context, siteID string) (identitySettings, error) {
	if s.identityStore == nil {
		return identitySettings{}, errors.New("identity settings store is not configured")
	}
	v, err := s.identityStore.GetIdentitySettings(ctx, siteID)
	return identitySettings{FaceMatching: v.FaceMatching, CrossCameraLinking: v.CrossCameraLinking, ReidWindowSec: v.ReidWindowSec, TrackHoldMs: v.TrackHoldMs, IdTailSec: v.IdTailSec, IncidentCapSec: v.IncidentCapSec, UpdatedBy: v.UpdatedBy, UpdatedAt: v.UpdatedAt}, err
}

func (s *Server) handleIdentitySettings(w http.ResponseWriter, r *http.Request, siteID string) {
	switch r.Method {
	case http.MethodGet:
		st, err := s.loadIdentitySettings(r.Context(), siteID)
		if err != nil {
			s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not read settings.", nil)
			return
		}
		if st.UpdatedBy != "" && s.identityStore != nil {
			st.UpdatedByName = s.identityStore.OperatorDisplayName(r.Context(), st.UpdatedBy)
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
			ReidWindowSec      *int  `json:"reid_window_sec"`
			TrackHoldMs        *int  `json:"track_hold_ms"`
			IdTailSec          *int  `json:"id_tail_sec"`
			IncidentCapSec     *int  `json:"incident_cap_sec"`
		}
		if json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&in) != nil || in.FaceMatching == nil || in.CrossCameraLinking == nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "face_matching and cross_camera_linking are required booleans.", nil)
			return
		}
		var err error
		if s.identityStore == nil {
			err = errors.New("identity settings store is not configured")
		} else {
			cur, _ := s.identityStore.GetIdentitySettings(r.Context(), siteID)
			next := ports.IdentitySettings{FaceMatching: *in.FaceMatching, CrossCameraLinking: *in.CrossCameraLinking, ReidWindowSec: cur.ReidWindowSec, TrackHoldMs: cur.TrackHoldMs, IdTailSec: cur.IdTailSec, IncidentCapSec: cur.IncidentCapSec}
			if in.ReidWindowSec != nil {
				next.ReidWindowSec = *in.ReidWindowSec
			}
			if in.TrackHoldMs != nil {
				next.TrackHoldMs = *in.TrackHoldMs
			}
			if in.IdTailSec != nil {
				next.IdTailSec = *in.IdTailSec
			}
			if in.IncidentCapSec != nil {
				next.IncidentCapSec = *in.IncidentCapSec
			}
			if next.IdTailSec < ports.MinIdTailSec || next.IdTailSec > ports.MaxIdTailSec {
				s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "id_tail_sec must be between 1 and 300 seconds.", nil)
				return
			}
			if next.IncidentCapSec < ports.MinIncidentCapSec || next.IncidentCapSec > ports.MaxIncidentCapSec {
				s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "incident_cap_sec must be between 30 and 21600 seconds.", nil)
				return
			}
			if next.ReidWindowSec < ports.MinReidWindowSec || next.ReidWindowSec > ports.MaxReidWindowSec {
				s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "reid_window_sec must be between 30 and 86400 seconds.", nil)
				return
			}
			if next.TrackHoldMs < ports.MinTrackHoldMs || next.TrackHoldMs > ports.MaxTrackHoldMs {
				s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "track_hold_ms must be between 500 and 10000.", nil)
				return
			}
			err = s.identityStore.SaveIdentitySettings(r.Context(), siteID, next, c.UserID)
		}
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
	payload := map[string]interface{}{"site_id": siteID, "face_matching": st.FaceMatching, "cross_camera_linking": st.CrossCameraLinking, "reid_window_sec": st.ReidWindowSec, "track_hold_ms": st.TrackHoldMs, "id_tail_sec": st.IdTailSec, "incident_cap_sec": st.IncidentCapSec}
	if st.FaceMatching {
		payload["employees"] = s.buildGallery(ctx, siteID)
	}
	b, _ := json.Marshal(payload)
	s.workerRaw(ctx, "/faces/settings", b)
}

// syncIdentityToWorkerBounded re-pushes the saved settings after a camera starts, so a worker that was
// restarted (power cut, update) does not run with the switches and times back at their defaults.
func (s *Server) syncIdentityToWorkerBounded(siteID string) {
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	s.syncIdentityToWorker(ctx, siteID)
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
	if s.employees != nil {
		list, _ := s.employees.ListGalleryPhotos(ctx, siteID)
		for _, p := range list {
			rows = append(rows, photoRow{id: p.ID, emp: p.EmployeeID, sealed: p.Sealed, emb: p.Embedding})
		}
	}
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
			if s.employees != nil {
				_ = s.employees.SaveEmbedding(ctx, siteID, p.id, sealed)
			}
		}
		out[p.emp] = append(out[p.emp], emb)
	}
	return out
}
