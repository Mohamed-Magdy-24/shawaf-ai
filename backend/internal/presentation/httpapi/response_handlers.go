package httpapi

import (
	"math"
	"net/http"
	"strconv"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/zoneshift"
)

// handleResponseStats answers the manager's questions about alerts: how many, how fast the first person reacted,
// how many are still waiting, and where and in which shift they happen (last N days, site time).
func (s *Server) handleResponseStats(w http.ResponseWriter, r *http.Request, siteID string) {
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
	if s.responseStats == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false})
		return
	}
	now := time.Now()
	from := now.Add(-time.Duration(days) * 24 * time.Hour)
	st, err := s.responseStats.ResponseStats(r.Context(), siteID, from, now.Add(time.Minute))
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	tz := "UTC"
	loc := time.UTC
	shifts := []map[string]interface{}{}
	if s.shifts != nil {
		list, err := s.shifts.ListShifts(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		if l, e := time.LoadLocation(st.Timezone); e == nil {
			tz, loc = st.Timezone, l
		}
		var sh []zoneshift.Shift
		for _, x := range list {
			sh = append(sh, zoneshift.Shift{ID: x.ID, Name: x.Name, StartMin: x.StartMin, EndMin: x.EndMin})
		}
		var cs []zoneshift.Crossing
		for _, h := range st.Hours {
			cs = append(cs, zoneshift.Crossing{Start: h.Start, In: h.Count})
		}
		for i, res := range zoneshift.CountByShift(sh, cs, loc, from, now.Add(time.Minute)) {
			shifts = append(shifts, map[string]interface{}{"shift_id": res.ShiftID, "name": res.ShiftName,
				"start": clock(list[i].StartMin), "end": clock(list[i].EndMin), "violations": res.In})
		}
	}
	cams := make([]map[string]interface{}, 0, len(st.Cameras))
	for _, c := range st.Cameras {
		cams = append(cams, map[string]interface{}{"camera_id": c.CameraID, "violations": c.Count})
	}
	round1 := func(v float64) float64 { return math.Round(v*10) / 10 }
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "timezone": tz, "days": days,
		"total": st.Total, "answered": st.Answered, "unanswered": st.Unanswered, "overdue": st.Overdue,
		"median_response_sec": round1(st.MedianSec), "slowest_response_sec": round1(st.SlowestSec),
		"shifts": shifts, "cameras": cams})
}
