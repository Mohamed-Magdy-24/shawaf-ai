package httpapi

import (
	"math"
	"net/http"
	"strconv"
)

// chartDays reads ?days= (7 to 90, default 14). It writes the 400 itself when the value is bad.
func chartDays(w http.ResponseWriter, r *http.Request) (int, bool) {
	days := 14
	if v := r.URL.Query().Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 7 || n > 90 {
			http.Error(w, `{"error":"days must be 7 to 90"}`, http.StatusBadRequest)
			return 0, false
		}
		days = n
	}
	return days, true
}

func round1(v float64) float64 { return math.Round(v*10) / 10 }

// handleResponseDaily returns, for each site-local day, how many alerts came, how many were answered or closed,
// and how long the first answer and the closing took (medians). Real violations only; empty days are included.
func (s *Server) handleResponseDaily(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	days, ok := chartDays(w, r)
	if !ok {
		return
	}
	if s.charts == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false, "days": days, "series": []interface{}{}})
		return
	}
	list, tz, err := s.charts.ResponseDaily(r.Context(), siteID, days)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	rows := make([]map[string]interface{}, 0, len(list))
	for _, x := range list {
		rows = append(rows, map[string]interface{}{"day": x.Day, "alerts": x.Alerts, "answered": x.Answered, "closed": x.Closed,
			"median_answer_sec": round1(x.MedianAnswerSec), "median_close_sec": round1(x.MedianCloseSec), "slowest_answer_sec": round1(x.SlowestAnswerSec)})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "timezone": tz, "days": days, "series": rows})
}

// handleZoneThroughput returns, per zone, how many times people entered it and how long it was occupied over the
// last N days, with the same numbers per day. Zone level only: no person is named.
func (s *Server) handleZoneThroughput(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	days, ok := chartDays(w, r)
	if !ok {
		return
	}
	if s.charts == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false, "days": days, "zones": []interface{}{}})
		return
	}
	list, tz, err := s.charts.ZoneDaily(r.Context(), siteID, days)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	type acc struct {
		name        string
		visits      int
		occ, person float64
		byDay       []map[string]interface{}
	}
	order := []string{}
	zs := map[string]*acc{}
	for _, x := range list {
		a, found := zs[x.ZoneID]
		if !found {
			a = &acc{name: x.ZoneName}
			zs[x.ZoneID] = a
			order = append(order, x.ZoneID)
		}
		if x.Day == "" {
			continue
		}
		if x.ZoneName != "" {
			a.name = x.ZoneName
		}
		a.visits += x.Visits
		a.occ += x.OccupiedSeconds
		a.person += x.PersonSeconds
		a.byDay = append(a.byDay, map[string]interface{}{"day": x.Day, "visits": x.Visits, "occupied_seconds": math.Round(x.OccupiedSeconds)})
	}
	zones := make([]map[string]interface{}, 0, len(order))
	for _, id := range order {
		a := zs[id]
		avg := 0.0
		if a.visits > 0 {
			avg = a.person / float64(a.visits)
		}
		if a.byDay == nil {
			a.byDay = []map[string]interface{}{}
		}
		zones = append(zones, map[string]interface{}{"zone_id": id, "zone_name": a.name, "visits": a.visits,
			"occupied_seconds": math.Round(a.occ), "person_seconds": math.Round(a.person), "avg_visit_seconds": math.Round(avg), "by_day": a.byDay})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "timezone": tz, "days": days, "zones": zones})
}
