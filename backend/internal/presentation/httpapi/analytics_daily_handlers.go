package httpapi

import (
	"database/sql"
	"net/http"
	"sort"
	"strconv"
	"time"
)

// DayCount is the number of violations on one calendar day of the site's timezone.
type DayCount struct {
	Date    string `json:"date"`
	Weekday string `json:"weekday"`
	Count   int    `json:"count"`
	Rank    int    `json:"rank"` // 1 = busiest day of the range; 0 when the day had none
}

type dailyPeriod struct {
	From  string `json:"from"`
	To    string `json:"to"`
	Total int    `json:"total"`
}

// DailyAnalyticsResponse is the by-day report for one site.
type DailyAnalyticsResponse struct {
	SiteID        string      `json:"site_id"`
	Timezone      string      `json:"timezone"`
	Days          []DayCount  `json:"days"`
	Period        dailyPeriod `json:"period"`
	Previous      dailyPeriod `json:"previous"`
	ChangePct     *float64    `json:"change_pct"` // null when the previous period had no violations
	Busiest       *DayCount   `json:"busiest"`
	Quietest      *DayCount   `json:"quietest"`
	AveragePerDay float64     `json:"average_per_day"`
	TopDays       []DayCount  `json:"top_days"`
	Metric        string      `json:"metric"`
	ByType        []TypeRow   `json:"by_type"`
}

// TypeRow is one violation type over the selected period.
type TypeRow struct {
	Type     string  `json:"type"`
	Count    int     `json:"count"`
	Resolved int     `json:"resolved"`
	LastAt   *string `json:"last_at"`
}

// metricClause maps a report metric to a SQL condition on violations. Only fixed strings are returned.
func metricClause(metric string) (string, bool) {
	switch metric {
	case "", "all":
		return "TRUE", true
	case "open":
		return "UPPER(status) IN ('NEW','ACKNOWLEDGED')", true
	case "resolved":
		return "UPPER(status) = 'RESOLVED'", true
	case "identified":
		return "(person_id IS NOT NULL AND person_id <> '' AND person_id <> 'unidentified')", true
	}
	return "", false
}

const maxDailySpan = 366

// handleAnalyticsDaily serves GET /api/v1/sites/{id}/analytics/daily?days=N&end=YYYY-MM-DD.
// Day boundaries are computed in the site's timezone. end defaults to today there.
func (s *Server) handleAnalyticsDaily(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if _, err := s.resolveRequestedSites(r, siteID); err != nil || siteID == "" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}
	days := 7
	if v := r.URL.Query().Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > maxDailySpan {
			s.writeError(w, http.StatusBadRequest, "INVALID_RANGE", "days must be between 1 and 366.", nil)
			return
		}
		days = n
	}
	metric := r.URL.Query().Get("metric")
	cond, ok := metricClause(metric)
	if !ok {
		s.writeError(w, http.StatusBadRequest, "INVALID_METRIC", "metric must be all, open, resolved or identified.", nil)
		return
	}
	if metric == "" {
		metric = "all"
	}
	if s.db == nil {
		s.writeError(w, http.StatusServiceUnavailable, "NO_DATABASE", "The database is not available.", nil)
		return
	}
	loc := s.siteLocation(r.Context(), siteID)
	today := time.Now().In(loc)
	endDay := time.Date(today.Year(), today.Month(), today.Day(), 0, 0, 0, 0, loc)
	if v := r.URL.Query().Get("end"); v != "" {
		d, err := time.ParseInLocation("2006-01-02", v, loc)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_DATE", "Use a date like 2026-11-25.", nil)
			return
		}
		endDay = d
	}
	start := endDay.AddDate(0, 0, -(days - 1))
	prevStart := start.AddDate(0, 0, -days)
	until := endDay.AddDate(0, 0, 1)

	counts := map[string]int{}
	var byType []TypeRow
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		rows, e := tx.QueryContext(r.Context(),
			`SELECT to_char(created_at AT TIME ZONE $2, 'YYYY-MM-DD'), count(*)
			   FROM violations WHERE site_id = $1 AND created_at >= $3 AND created_at < $4 AND `+cond+`
			  GROUP BY 1`, siteID, loc.String(), prevStart, until)
		if e != nil {
			return e
		}
		defer rows.Close()
		for rows.Next() {
			var d string
			var c int
			if e := rows.Scan(&d, &c); e != nil {
				return e
			}
			counts[d] = c
		}
		if e := rows.Err(); e != nil {
			return e
		}
		tr, e := tx.QueryContext(r.Context(),
			`SELECT type, count(*), count(*) FILTER (WHERE UPPER(status)='RESOLVED'), max(created_at)
			   FROM violations WHERE site_id = $1 AND created_at >= $2 AND created_at < $3 AND `+cond+`
			  GROUP BY type ORDER BY count(*) DESC, type`, siteID, start, until)
		if e != nil {
			return e
		}
		defer tr.Close()
		for tr.Next() {
			var row TypeRow
			var last time.Time
			if e := tr.Scan(&row.Type, &row.Count, &row.Resolved, &last); e != nil {
				return e
			}
			l := last.In(loc).Format(time.RFC3339)
			row.LastAt = &l
			byType = append(byType, row)
		}
		return tr.Err()
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The daily report could not be computed.", err)
		return
	}
	resp := buildDailyResponse(siteID, loc, start, endDay, days, counts)
	resp.Metric = metric
	resp.ByType = byType
	if resp.ByType == nil {
		resp.ByType = []TypeRow{}
	}
	s.writeJSON(w, http.StatusOK, resp)
}

// buildDailyResponse is pure so it can be tested without a database.
func buildDailyResponse(siteID string, loc *time.Location, start, end time.Time, days int, counts map[string]int) DailyAnalyticsResponse {
	const f = "2006-01-02"
	resp := DailyAnalyticsResponse{SiteID: siteID, Timezone: loc.String(), Days: make([]DayCount, 0, days), TopDays: []DayCount{}}
	total := 0
	for i := 0; i < days; i++ {
		d := start.AddDate(0, 0, i)
		c := counts[d.Format(f)]
		total += c
		resp.Days = append(resp.Days, DayCount{Date: d.Format(f), Weekday: d.Weekday().String()[:3], Count: c})
	}
	prevStart := start.AddDate(0, 0, -days)
	prevTotal := 0
	for i := 0; i < days; i++ {
		prevTotal += counts[prevStart.AddDate(0, 0, i).Format(f)]
	}
	resp.Period = dailyPeriod{From: start.Format(f), To: end.Format(f), Total: total}
	resp.Previous = dailyPeriod{From: prevStart.Format(f), To: start.AddDate(0, 0, -1).Format(f), Total: prevTotal}
	if prevTotal > 0 {
		v := float64(total-prevTotal) / float64(prevTotal) * 100
		resp.ChangePct = &v
	}
	resp.AveragePerDay = float64(total) / float64(days)

	// Rank days with at least one violation: most first, earlier date wins a tie.
	idx := make([]int, 0, days)
	for i, d := range resp.Days {
		if d.Count > 0 {
			idx = append(idx, i)
		}
	}
	sort.SliceStable(idx, func(a, b int) bool { return resp.Days[idx[a]].Count > resp.Days[idx[b]].Count })
	for r, i := range idx {
		resp.Days[i].Rank = r + 1
	}
	for r := 0; r < len(idx) && r < 3; r++ {
		resp.TopDays = append(resp.TopDays, resp.Days[idx[r]])
	}
	if total > 0 {
		b := resp.Days[idx[0]]
		resp.Busiest = &b
		q := resp.Days[0]
		for _, d := range resp.Days {
			if d.Count < q.Count {
				q = d
			}
		}
		resp.Quietest = &q
	}
	return resp
}
