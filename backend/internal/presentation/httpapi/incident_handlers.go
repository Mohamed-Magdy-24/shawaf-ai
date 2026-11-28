package httpapi

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// The matched head crop is a small JPEG; anything larger is refused rather than stored.
const maxIdentityPhotoB64 = 700 << 10

func identityPhotoAAD(siteID, incidentID string) []byte {
	return []byte(siteID + "|" + incidentID + "|identity-photo")
}

var clipRelPattern = regexp.MustCompile(`^[0-9a-f-]{36}/incidents/[0-9a-f-]{36}/incident\.mp4$`)

type workerIncident struct {
	ID         string   `json:"id"`
	EmployeeID *string  `json:"employee_id"`
	MatchScore float64  `json:"match_score"`
	StartedAt  float64  `json:"started_at"`
	Identified *float64 `json:"identified_at"`
	EndedAt    float64  `json:"ended_at"`
	EndReason  string   `json:"end_reason"`
	Cameras    []string `json:"cameras"`
	ClipRel    string   `json:"clip_rel"`
	// Reported again by the worker when a person is identified after the safety stop.
	LateIdentification bool   `json:"late_identification"`
	IdentityPhoto      string `json:"identity_photo"` // base64 JPEG of the matched head, sealed here before storing
	Sightings          []struct {
		CameraID  string  `json:"camera_id"`
		FirstSeen float64 `json:"first_seen"`
		LastSeen  float64 `json:"last_seen"`
	} `json:"sightings"`
}

func fromUnix(f float64) time.Time {
	return time.Unix(int64(f), int64((f-float64(int64(f)))*1e9)).UTC()
}

// StartIncidentSync stores incidents the worker has closed. The worker is private and only ever
// reports for its own site; everything it sends is validated before it is stored.
func (s *Server) StartIncidentSync(ctx context.Context, every time.Duration) {
	go func() {
		t := time.NewTicker(every)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				s.SyncIncidentsOnce(ctx)
			}
		}
	}()
}

// SyncIncidentsOnce pulls finished incidents from the worker, stores them, then acknowledges them.
func (s *Server) SyncIncidentsOnce(ctx context.Context) int {
	out, code := s.workerRequest(ctx, http.MethodGet, "/incidents/pending", nil)
	if code != http.StatusOK {
		return 0
	}
	siteID, _ := out["site_id"].(string)
	if _, err := uuid.Parse(siteID); err != nil {
		return 0
	}
	raw, _ := json.Marshal(out["incidents"])
	var list []workerIncident
	if json.Unmarshal(raw, &list) != nil || len(list) == 0 {
		return 0
	}
	var done []string
	for _, in := range list {
		if err := s.storeIncident(ctx, siteID, in); err != nil {
			log.Printf("[incidents] could not store %s: %v", in.ID, err)
			continue
		}
		done = append(done, in.ID)
	}
	if len(done) > 0 {
		s.workerRequest(ctx, http.MethodPost, "/incidents/ack", map[string]interface{}{"ids": done})
	}
	return len(done)
}

func (s *Server) storeIncident(ctx context.Context, siteID string, in workerIncident) error {
	if _, err := uuid.Parse(in.ID); err != nil {
		return nil // malformed: drop it (acked) rather than retry forever
	}
	switch in.EndReason {
	case "identified", "left", "hard_cap":
	default:
		in.EndReason = "worker_stopped"
	}
	clip := ""
	if clipRelPattern.MatchString(in.ClipRel) && strings.HasPrefix(in.ClipRel, siteID+"/incidents/"+in.ID+"/") {
		clip = in.ClipRel
	}
	if len(in.Cameras) > 20 || len(in.Sightings) > 20 {
		return nil
	}
	if s.incidents == nil {
		return nil
	}
	var identAt *time.Time
	if in.Identified != nil {
		t := fromUnix(*in.Identified)
		identAt = &t
	}
	var sealed []byte
	if in.IdentityPhoto != "" && len(in.IdentityPhoto) <= maxIdentityPhotoB64 && in.EmployeeID != nil {
		if raw, e := base64.StdEncoding.DecodeString(in.IdentityPhoto); e == nil && len(raw) > 0 {
			if v, e := s.photoSeal(); e == nil {
				sealed, _ = v.Seal(raw, identityPhotoAAD(siteID, in.ID))
			}
		}
	}
	if in.LateIdentification {
		if in.EmployeeID == nil || *in.EmployeeID == "" || in.Identified == nil {
			return nil
		}
		_, err := s.incidents.UpdateIdentity(ctx, siteID, in.ID, *in.EmployeeID, fromUnix(*in.Identified), in.MatchScore, sealed)
		return err
	}
	rec := ports.IncidentInput{ID: in.ID, EmployeeID: in.EmployeeID, MatchScore: in.MatchScore,
		StartedAt: fromUnix(in.StartedAt), IdentifiedAt: identAt, EndedAt: fromUnix(in.EndedAt),
		EndReason: in.EndReason, Cameras: in.Cameras, ClipPath: clip, IdentityPhotoSealed: sealed}
	for _, sg := range in.Sightings {
		rec.Sightings = append(rec.Sightings, ports.IncidentSighting{CameraID: sg.CameraID, FirstSeen: fromUnix(sg.FirstSeen), LastSeen: fromUnix(sg.LastSeen)})
	}
	return s.incidents.StoreIncident(ctx, siteID, rec)
}

func incidentViewOf(r ports.IncidentSummary) incidentView {
	return incidentView{ID: r.ID, EmployeeID: r.EmployeeID, EmployeeName: r.EmployeeName, Department: r.Department,
		MatchScore: r.MatchScore, StartedAt: r.StartedAt, IdentifiedAt: r.IdentifiedAt, EndedAt: r.EndedAt,
		EndReason: r.EndReason, Cameras: r.Cameras, HasClip: r.HasClip, HasIdentityPhoto: r.HasIdentityPhoto}
}

type incidentView struct {
	ID               string          `json:"id"`
	EmployeeID       *string         `json:"employee_id"`
	EmployeeName     *string         `json:"employee_name"`
	Department       *string         `json:"department"`
	MatchScore       *float64        `json:"match_score"`
	StartedAt        time.Time       `json:"started_at"`
	IdentifiedAt     *time.Time      `json:"identified_at"`
	EndedAt          *time.Time      `json:"ended_at"`
	EndReason        *string         `json:"end_reason"`
	Cameras          []string        `json:"cameras"`
	HasClip          bool            `json:"has_clip"`
	HasIdentityPhoto bool            `json:"has_identity_photo"`
	SiteName         string          `json:"site_name,omitempty"`
	Journey          []incidentStop  `json:"journey,omitempty"`
	Violations       []incidentViol  `json:"violations,omitempty"`
	_                json.RawMessage `json:"-"`
}
type incidentStop struct {
	CameraID   string    `json:"camera_id"`
	CameraName string    `json:"camera_name"`
	FirstSeen  time.Time `json:"first_seen"`
	LastSeen   time.Time `json:"last_seen"`
}
type incidentViol struct {
	ID        string    `json:"id"`
	Type      string    `json:"type"`
	CameraID  string    `json:"camera_id"`
	CreatedAt time.Time `json:"created_at"`
}

func (s *Server) handleIncidents(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	// parts: api v1 sites {site} incidents [{id} [clip]]
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
		return
	}
	if len(parts) == 5 || (len(parts) == 6 && parts[5] == "") {
		s.listIncidents(w, r, siteID)
		return
	}
	id := parts[5]
	if _, err := uuid.Parse(id); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "Incident id is not valid.", nil)
		return
	}
	if len(parts) == 7 && parts[6] == "clip" {
		s.serveIncidentClip(w, r, siteID, id)
		return
	}
	if len(parts) == 7 && parts[6] == "identity-photo" {
		s.serveIdentityPhoto(w, r, siteID, id)
		return
	}
	if len(parts) != 6 {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Not found.", nil)
		return
	}
	if s.incidents == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Incidents are temporarily unavailable.", nil)
		return
	}
	det, err := s.incidents.GetIncident(r.Context(), siteID, id)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Incident not found.", nil)
		return
	}
	if err != nil {
		s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not read the incident.", nil)
		return
	}
	v := incidentViewOf(det.IncidentSummary)
	v.SiteName = det.SiteName
	for _, st := range det.Journey {
		v.Journey = append(v.Journey, incidentStop{CameraID: st.CameraID, CameraName: st.CameraName, FirstSeen: st.FirstSeen, LastSeen: st.LastSeen})
	}
	for _, x := range det.Violations {
		v.Violations = append(v.Violations, incidentViol{ID: x.ID, Type: x.Type, CameraID: x.CameraID, CreatedAt: x.CreatedAt})
	}
	s.writeJSON(w, http.StatusOK, v)
}

func (s *Server) listIncidents(w http.ResponseWriter, r *http.Request, siteID string) {
	out := []incidentView{}
	var recs []ports.IncidentSummary
	var err error
	if s.incidents != nil {
		recs, err = s.incidents.ListIncidents(r.Context(), siteID)
	}
	for _, rec := range recs {
		out = append(out, incidentViewOf(rec))
	}
	if err != nil {
		s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not list incidents.", nil)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"incidents": out})
}

func (s *Server) serveIncidentClip(w http.ResponseWriter, r *http.Request, siteID, id string) {
	if s.incidents == nil {
		http.NotFound(w, r)
		return
	}
	clip, err := s.incidents.IncidentClipPath(r.Context(), siteID, id)
	if err != nil || clip == "" || !clipRelPattern.MatchString(clip) || !strings.HasPrefix(clip, siteID+"/") {
		http.NotFound(w, r)
		return
	}
	root, e := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, siteID))
	if e != nil {
		http.NotFound(w, r)
		return
	}
	full, e := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, filepath.Clean(clip)))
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
	w.Header().Set("Content-Type", "video/mp4")
	http.ServeFile(w, r, full)
}

// serveIdentityPhoto returns the matched head crop. Like every biometric photo it is admin only and
// is decrypted per request, never cached.
func (s *Server) serveIdentityPhoto(w http.ResponseWriter, r *http.Request, siteID, id string) {
	if s.requireAdmin(w, r) == nil {
		return
	}
	if s.incidents == nil {
		http.NotFound(w, r)
		return
	}
	sealed, err := s.incidents.IdentityPhotoSealed(r.Context(), siteID, id)
	if err != nil || len(sealed) == 0 {
		http.NotFound(w, r)
		return
	}
	v, err := s.photoSeal()
	if err != nil {
		http.NotFound(w, r)
		return
	}
	plain, err := v.Open(sealed, identityPhotoAAD(siteID, id))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("Content-Type", "image/jpeg")
	_, _ = w.Write(plain)
}
