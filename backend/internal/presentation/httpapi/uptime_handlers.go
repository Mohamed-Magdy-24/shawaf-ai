package httpapi

import (
	"net/http"
	"strconv"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// handleCameraUptime reports, per camera, the share of 5-minute steps that had a heartbeat in the last N days.
func (s *Server) handleCameraUptime(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	days := 7
	if v := r.URL.Query().Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 90 {
			http.Error(w, `{"error":"days must be 1 to 90"}`, http.StatusBadRequest)
			return
		}
		days = n
	}
	if s.uptime == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false})
		return
	}
	now := time.Now()
	from := now.Add(-time.Duration(days) * 24 * time.Hour)
	list, err := s.uptime.CameraHeartbeatUptime(r.Context(), siteID, from, now.Add(time.Minute))
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	cams := make([]map[string]interface{}, 0, len(list))
	for _, u := range list {
		pct := 0.0
		if u.Expected > 0 {
			pct = float64(u.Present) / float64(u.Expected) * 100
		}
		cams = append(cams, map[string]interface{}{
			"camera_id": u.CameraID, "uptime_pct": pct, "present_steps": u.Present, "expected_steps": u.Expected,
			"first_heartbeat": u.FirstBeat.UTC().Format(time.RFC3339),
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"available": true, "days": days, "step_minutes": int(ports.UptimeBucket / time.Minute), "cameras": cams,
	})
}
