package httpapi

import (
	"encoding/json"
	"io"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zoneshift"
)

const maxShifts = 8

type shiftJSON struct {
	ID    string `json:"id,omitempty"`
	Name  string `json:"name"`
	Start string `json:"start"` // "HH:MM" site-local
	End   string `json:"end"`
}

func parseClock(v string) (int, bool) {
	if len(v) != 5 || v[2] != ':' {
		return 0, false
	}
	h, e1 := strconv.Atoi(v[:2])
	m, e2 := strconv.Atoi(v[3:])
	if e1 != nil || e2 != nil || h < 0 || h > 23 || m < 0 || m > 59 {
		return 0, false
	}
	return h*60 + m, true
}

func clock(min int) string {
	return time.Date(2000, 1, 1, min/60, min%60, 0, 0, time.UTC).Format("15:04")
}

// handleShifts lets anyone with site access read the site's shifts and an admin replace them.
func (s *Server) handleShifts(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.shifts == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Shifts are not available.", nil)
		return
	}
	switch r.Method {
	case http.MethodGet:
		list, err := s.shifts.ListShifts(r.Context(), siteID)
		if err != nil {
			s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not read shifts.", nil)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"shifts": shiftsView(list)})
	case http.MethodPut:
		if s.requireAdmin(w, r) == nil {
			return
		}
		var in struct {
			Shifts []shiftJSON `json:"shifts"`
		}
		dec := json.NewDecoder(io.LimitReader(r.Body, 16<<10))
		dec.DisallowUnknownFields()
		if dec.Decode(&in) != nil || len(in.Shifts) > maxShifts {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send up to 8 shifts.", nil)
			return
		}
		var list []ports.Shift
		seen := map[string]bool{}
		for _, sh := range in.Shifts {
			name := strings.TrimSpace(sh.Name)
			st, ok1 := parseClock(sh.Start)
			en, ok2 := parseClock(sh.End)
			if name == "" || utf8.RuneCountInString(name) > 60 || !plainLabel(name) || !ok1 || !ok2 || st == en {
				s.writeError(w, http.StatusBadRequest, "INVALID_SHIFT", "Each shift needs a name (60 characters at most) and different start and end times as HH:MM.", nil)
				return
			}
			if seen[strings.ToLower(name)] {
				s.writeError(w, http.StatusBadRequest, "DUPLICATE_SHIFT", "Two shifts have the same name.", nil)
				return
			}
			seen[strings.ToLower(name)] = true
			list = append(list, ports.Shift{Name: name, StartMin: st, EndMin: en})
		}
		if err := s.shifts.ReplaceShifts(r.Context(), siteID, list); err != nil {
			s.writeError(w, http.StatusInternalServerError, "INTERNAL", "Could not save shifts.", nil)
			return
		}
		saved, _ := s.shifts.ListShifts(r.Context(), siteID)
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"shifts": shiftsView(saved)})
	default:
		w.Header().Set("Allow", "GET, PUT")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

func shiftsView(list []ports.Shift) []shiftJSON {
	out := make([]shiftJSON, 0, len(list))
	for _, x := range list {
		out = append(out, shiftJSON{ID: x.ID, Name: x.Name, Start: clock(x.StartMin), End: clock(x.EndMin)})
	}
	return out
}

// handleZoneShifts reports, for each shift and zone, how much of the shift time the zone was occupied (last N days, site time).
func (s *Server) handleZoneShifts(w http.ResponseWriter, r *http.Request, siteID string) {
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
	if s.zoneActivity == nil || s.shifts == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false, "shifts": []interface{}{}})
		return
	}
	list, err := s.shifts.ListShifts(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	now := time.Now()
	from := now.Add(-time.Duration(days) * 24 * time.Hour)
	set, err := s.zoneActivity.ZoneSpans(r.Context(), siteID, from, now)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	loc, lerr := time.LoadLocation(set.Timezone)
	if lerr != nil {
		loc = time.UTC
	}
	var sh []zoneshift.Shift
	for _, x := range list {
		sh = append(sh, zoneshift.Shift{ID: x.ID, Name: x.Name, StartMin: x.StartMin, EndMin: x.EndMin})
	}
	var ids []string
	names := map[string]string{}
	for _, z := range set.Zones {
		ids = append(ids, z.ZoneID)
		names[z.ZoneID] = z.ZoneName
	}
	var ivs []zoneshift.Interval
	for _, sp := range set.Spans {
		ivs = append(ivs, zoneshift.Interval{ZoneID: sp.ZoneID, Start: sp.Start, End: sp.End})
	}
	res := zoneshift.Compute(sh, ids, ivs, loc, from, now)
	byShift := map[string][]map[string]interface{}{}
	for _, x := range res {
		byShift[x.ShiftID] = append(byShift[x.ShiftID], map[string]interface{}{
			"zone_id": x.ZoneID, "zone_name": names[x.ZoneID],
			"occupied_minutes": math.Round(x.OccupiedSeconds/6) / 10, "occupancy_pct": math.Round(x.Pct()*10) / 10,
		})
	}
	out := make([]map[string]interface{}, 0, len(list))
	for _, x := range list {
		avail := zoneshift.Available(zoneshift.Shift{ID: x.ID, StartMin: x.StartMin, EndMin: x.EndMin}, loc, from, now)
		zs := byShift[x.ID]
		if zs == nil {
			zs = []map[string]interface{}{}
		}
		out = append(out, map[string]interface{}{"shift_id": x.ID, "name": x.Name, "start": clock(x.StartMin), "end": clock(x.EndMin),
			"shift_minutes_in_window": math.Round(avail/6) / 10, "zones": zs})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "timezone": set.Timezone, "days": days, "shifts": out})
}

// plainLabel keeps names to plain text: no control characters and no markup brackets.
func plainLabel(s string) bool {
	for _, r := range s {
		if r < 32 || r == 127 || r == '<' || r == '>' || r == '&' {
			return false
		}
	}
	return true
}
