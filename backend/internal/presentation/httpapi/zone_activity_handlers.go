package httpapi

import (
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

const maxZoneActivityBytes = 64 << 10

type zoneActivityReport struct {
	SiteID    string `json:"site_id"`
	CameraID  string `json:"camera_id"`
	ZoneID    string `json:"zone_id"`
	Intervals []struct {
		IntervalID    string  `json:"interval_id"`
		StartedAt     float64 `json:"started_at"`
		EndedAt       float64 `json:"ended_at"`
		PeakPeople    int     `json:"peak_people"`
		PersonSeconds float64 `json:"person_seconds"`
		Visits        int     `json:"visits"`
		Open          bool    `json:"open"`
	} `json:"intervals"`
}

// handleEdgeZoneActivity receives zone occupancy intervals from the worker (shared-secret auth).
func (s *Server) handleEdgeZoneActivity(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.zoneActivity == nil {
		http.Error(w, `{"error":"zone activity unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req zoneActivityReport
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxZoneActivityBytes)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(req.SiteID); err != nil || req.CameraID == "" || req.ZoneID == "" || len(req.Intervals) == 0 || len(req.Intervals) > 100 {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	now := time.Now()
	var in []ports.ZoneInterval
	for _, i := range req.Intervals {
		if _, err := uuid.Parse(i.IntervalID); err != nil || math.IsNaN(i.StartedAt) || math.IsNaN(i.EndedAt) ||
			i.EndedAt < i.StartedAt || i.PeakPeople < 0 || i.PeakPeople > 1000 || i.Visits < 0 || i.Visits > 100000 ||
			i.PersonSeconds < 0 || math.IsNaN(i.PersonSeconds) {
			http.Error(w, `{"error":"invalid interval"}`, http.StatusBadRequest)
			return
		}
		st, en := fromUnix(i.StartedAt), fromUnix(i.EndedAt)
		if en.After(now.Add(5*time.Minute)) || en.Sub(st) > 24*time.Hour {
			http.Error(w, `{"error":"invalid interval"}`, http.StatusBadRequest)
			return
		}
		// A person cannot be inside for longer than the interval lasts times the people present.
		ps := math.Min(i.PersonSeconds, en.Sub(st).Seconds()*float64(max(i.PeakPeople, 1))+1)
		in = append(in, ports.ZoneInterval{ID: i.IntervalID, StartedAt: st, EndedAt: en, PeakPeople: i.PeakPeople, PersonSeconds: ps, Visits: i.Visits, Closed: !i.Open})
	}
	err := s.zoneActivity.RecordZoneActivity(r.Context(), req.SiteID, req.CameraID, req.ZoneID, in)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"unknown camera or zone"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": len(in)})
}

// handleZoneActivity returns how each zone of the site was used in a window (default: today, site-local midnight to now).
func (s *Server) handleZoneActivity(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.zoneActivity == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"zones": []interface{}{}, "available": false})
		return
	}
	now := time.Now()
	from := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	switch r.URL.Query().Get("window") {
	case "", "today":
	case "24h":
		from = now.Add(-24 * time.Hour)
	case "7d":
		from = now.Add(-7 * 24 * time.Hour)
	default:
		http.Error(w, `{"error":"window must be today, 24h or 7d"}`, http.StatusBadRequest)
		return
	}
	rows, err := s.zoneActivity.ZoneActivity(r.Context(), siteID, from, now)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	span := now.Sub(from).Seconds()
	zones := make([]map[string]interface{}, 0, len(rows))
	for _, z := range rows {
		occ := math.Min(z.OccupiedSeconds, span)
		avg := 0.0
		if z.Visits > 0 {
			avg = z.PersonSeconds / float64(z.Visits)
		}
		zones = append(zones, map[string]interface{}{
			"zone_id": z.ZoneID, "zone_name": z.ZoneName, "camera_id": z.CameraID,
			"occupied_seconds": math.Round(occ), "occupancy_pct": math.Round(occ/span*1000) / 10,
			"visits": z.Visits, "peak_people": z.PeakPeople, "avg_dwell_seconds": math.Round(avg), "last_active": z.LastActive,
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"zones": zones, "available": true,
		"from": from, "to": now, "window_seconds": math.Round(span)})
}
