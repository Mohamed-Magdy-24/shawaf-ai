package httpapi

import (
	"encoding/csv"
	"net/http"
	"strconv"
)

// handleTrends returns week-by-week site numbers (alerts, response time, safety signals, zone time, gate counts).
// With format=csv the same rows come back as a spreadsheet file. Every column is a date or a number.
func (s *Server) handleTrends(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	weeks := 8
	if v := r.URL.Query().Get("weeks"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 2 || n > 26 {
			http.Error(w, `{"error":"weeks must be 2 to 26"}`, http.StatusBadRequest)
			return
		}
		weeks = n
	}
	format := r.URL.Query().Get("format")
	if format != "" && format != "json" && format != "csv" {
		http.Error(w, `{"error":"format must be json or csv"}`, http.StatusBadRequest)
		return
	}
	if s.trends == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false, "weeks": []interface{}{}})
		return
	}
	list, tz, err := s.trends.WeeklyTrends(r.Context(), siteID, weeks)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if format == "csv" {
		w.Header().Set("Content-Type", "text/csv; charset=utf-8")
		w.Header().Set("Content-Disposition", `attachment; filename="weekly-trends.csv"`)
		cw := csv.NewWriter(w)
		_ = cw.Write([]string{"week_start", "alerts", "answered", "median_response_sec", "safety_signals", "confirmed_signals", "occupied_person_hours", "zone_visits", "gate_in", "gate_out"})
		f := func(v float64) string { return strconv.FormatFloat(v, 'f', 2, 64) }
		for _, x := range list {
			_ = cw.Write([]string{x.WeekStart, strconv.Itoa(x.Alerts), strconv.Itoa(x.Answered), f(x.MedianResponseSec),
				strconv.Itoa(x.SafetySignals), strconv.Itoa(x.ConfirmedSignals), f(x.OccupiedPersonHours),
				strconv.Itoa(x.ZoneVisits), strconv.Itoa(x.GateIn), strconv.Itoa(x.GateOut)})
		}
		cw.Flush()
		return
	}
	rows := make([]map[string]interface{}, 0, len(list))
	for _, x := range list {
		rows = append(rows, map[string]interface{}{
			"week_start": x.WeekStart, "alerts": x.Alerts, "answered": x.Answered, "median_response_sec": x.MedianResponseSec,
			"safety_signals": x.SafetySignals, "confirmed_signals": x.ConfirmedSignals,
			"occupied_person_hours": x.OccupiedPersonHours, "zone_visits": x.ZoneVisits, "gate_in": x.GateIn, "gate_out": x.GateOut,
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "timezone": tz, "weeks": rows, "days": weeks * 7})
}
