package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/lib/pq"
)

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
	Sightings  []struct {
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
	return s.withSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		// A name is only kept for an active employee of this site while face matching is on.
		var emp sql.NullString
		if in.EmployeeID != nil && *in.EmployeeID != "" {
			var id string
			err := tx.QueryRow(`SELECT e.employee_id FROM employees e JOIN site_identity_settings s ON s.site_id=e.site_id AND s.face_matching
				WHERE e.site_id=$1 AND e.employee_id=$2 AND e.is_active`, siteID, *in.EmployeeID).Scan(&id)
			if err == nil {
				emp = sql.NullString{String: id, Valid: true}
			} else if err != sql.ErrNoRows {
				return err
			}
		}
		var identAt sql.NullTime
		if in.Identified != nil && emp.Valid {
			identAt = sql.NullTime{Time: fromUnix(*in.Identified), Valid: true}
		}
		// Only cameras that belong to this site are kept.
		rows, err := tx.Query(`SELECT camera_id FROM cameras WHERE site_id=$1 AND camera_id = ANY($2)`, siteID, pq.Array(in.Cameras))
		if err != nil {
			return err
		}
		valid := map[string]bool{}
		for rows.Next() {
			var c string
			_ = rows.Scan(&c)
			valid[c] = true
		}
		rows.Close()
		var cams []string
		for _, c := range in.Cameras {
			if valid[c] {
				cams = append(cams, c)
			}
		}
		if len(cams) == 0 {
			return nil
		}
		started, ended := fromUnix(in.StartedAt), fromUnix(in.EndedAt)
		res, err := tx.Exec(`INSERT INTO incidents (id, site_id, employee_id, match_score, started_at, identified_at, ended_at, end_reason, cameras, clip_path)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) ON CONFLICT (id) DO NOTHING`,
			in.ID, siteID, emp, float32(in.MatchScore), started, identAt, ended, in.EndReason, pq.Array(cams), clip)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return nil
		}
		for _, sg := range in.Sightings {
			if valid[sg.CameraID] {
				if _, err := tx.Exec(`INSERT INTO incident_sightings (incident_id, site_id, camera_id, first_seen, last_seen) VALUES ($1,$2,$3,$4,$5)`,
					in.ID, siteID, sg.CameraID, fromUnix(sg.FirstSeen), fromUnix(sg.LastSeen)); err != nil {
					return err
				}
			}
		}
		// Link the violations raised on these cameras during the incident, and carry the lead to them.
		_, err = tx.Exec(`UPDATE violations SET incident_id=$1, person_id = COALESCE(person_id, $2)
			WHERE site_id=$3 AND camera_id = ANY($4) AND incident_id IS NULL AND created_at BETWEEN $5 AND $6`,
			in.ID, emp, siteID, pq.Array(cams), started.Add(-5*time.Second), ended.Add(5*time.Second))
		return err
	})
}

type incidentView struct {
	ID           string          `json:"id"`
	EmployeeID   *string         `json:"employee_id"`
	EmployeeName *string         `json:"employee_name"`
	Department   *string         `json:"department"`
	MatchScore   *float64        `json:"match_score"`
	StartedAt    time.Time       `json:"started_at"`
	IdentifiedAt *time.Time      `json:"identified_at"`
	EndedAt      *time.Time      `json:"ended_at"`
	EndReason    *string         `json:"end_reason"`
	Cameras      []string        `json:"cameras"`
	HasClip      bool            `json:"has_clip"`
	Journey      []incidentStop  `json:"journey,omitempty"`
	Violations   []incidentViol  `json:"violations,omitempty"`
	_            json.RawMessage `json:"-"`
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
	if len(parts) != 6 {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Not found.", nil)
		return
	}
	var v incidentView
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		var clip string
		var cams pq.StringArray
		e := tx.QueryRow(`SELECT i.id::text, i.employee_id, e.full_name, e.department, i.match_score, i.started_at, i.identified_at, i.ended_at, i.end_reason, i.cameras, i.clip_path
			FROM incidents i LEFT JOIN employees e ON e.site_id=i.site_id AND e.employee_id=i.employee_id WHERE i.site_id=$1 AND i.id=$2`, siteID, id).
			Scan(&v.ID, &v.EmployeeID, &v.EmployeeName, &v.Department, &v.MatchScore, &v.StartedAt, &v.IdentifiedAt, &v.EndedAt, &v.EndReason, &cams, &clip)
		if e != nil {
			return e
		}
		v.Cameras, v.HasClip = cams, clip != ""
		rs, e := tx.Query(`SELECT s.camera_id, COALESCE(c.name, s.camera_id), s.first_seen, s.last_seen FROM incident_sightings s
			LEFT JOIN cameras c ON c.site_id=s.site_id AND c.camera_id=s.camera_id WHERE s.incident_id=$1 AND s.site_id=$2 ORDER BY s.first_seen`, id, siteID)
		if e != nil {
			return e
		}
		for rs.Next() {
			var st incidentStop
			_ = rs.Scan(&st.CameraID, &st.CameraName, &st.FirstSeen, &st.LastSeen)
			v.Journey = append(v.Journey, st)
		}
		rs.Close()
		vs, e := tx.Query(`SELECT id::text, type, camera_id, created_at FROM violations WHERE site_id=$1 AND incident_id=$2 ORDER BY created_at`, siteID, id)
		if e != nil {
			return e
		}
		defer vs.Close()
		for vs.Next() {
			var x incidentViol
			_ = vs.Scan(&x.ID, &x.Type, &x.CameraID, &x.CreatedAt)
			v.Violations = append(v.Violations, x)
		}
		return nil
	})
	if err == sql.ErrNoRows {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Incident not found.", nil)
		return
	}
	if err != nil {
		s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not read the incident.", nil)
		return
	}
	s.writeJSON(w, http.StatusOK, v)
}

func (s *Server) listIncidents(w http.ResponseWriter, r *http.Request, siteID string) {
	out := []incidentView{}
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		rs, e := tx.Query(`SELECT i.id::text, i.employee_id, e.full_name, e.department, i.match_score, i.started_at, i.identified_at, i.ended_at, i.end_reason, i.cameras, i.clip_path <> ''
			FROM incidents i LEFT JOIN employees e ON e.site_id=i.site_id AND e.employee_id=i.employee_id WHERE i.site_id=$1 ORDER BY i.started_at DESC LIMIT 100`, siteID)
		if e != nil {
			return e
		}
		defer rs.Close()
		for rs.Next() {
			var v incidentView
			var cams pq.StringArray
			if e := rs.Scan(&v.ID, &v.EmployeeID, &v.EmployeeName, &v.Department, &v.MatchScore, &v.StartedAt, &v.IdentifiedAt, &v.EndedAt, &v.EndReason, &cams, &v.HasClip); e != nil {
				return e
			}
			v.Cameras = cams
			out = append(out, v)
		}
		return rs.Err()
	})
	if err != nil {
		s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not list incidents.", nil)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"incidents": out})
}

func (s *Server) serveIncidentClip(w http.ResponseWriter, r *http.Request, siteID, id string) {
	var clip string
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		return tx.QueryRow(`SELECT clip_path FROM incidents WHERE site_id=$1 AND id=$2`, siteID, id).Scan(&clip)
	})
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
