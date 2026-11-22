package httpapi

import (
	"database/sql"
	"encoding/csv"
	"fmt"
	"math"
	"net/http"
	"strings"
	"time"

	"github.com/xuri/excelize/v2"
)

// ViolationTypeStat holds violation type count and normalized percentage summing strictly to 100.0%
type ViolationTypeStat struct {
	Type       string  `json:"type"`
	Count      int     `json:"count"`
	Percentage float64 `json:"percentage"`
}

// CameraViolationStat holds camera-specific incident counts and uptime percentage
type CameraViolationStat struct {
	CameraID         string  `json:"camera_id"`
	CameraName       string  `json:"camera_name"`
	Count            int     `json:"count"`
	UptimePercentage float64 `json:"uptime_percentage"`
}

// SiteViolationStat holds site-specific incident counts and uptime percentage
type SiteViolationStat struct {
	SiteID           string  `json:"site_id"`
	SiteName         string  `json:"site_name"`
	Count            int     `json:"count"`
	UptimePercentage float64 `json:"uptime_percentage"`
}

// TimeBucket holds time-series chart points
type TimeBucket struct {
	Label string `json:"label"` // Hour (00:00) or Date (YYYY-MM-DD)
	Count int    `json:"count"`
}

// RepeatOffenderStat holds repeat offender profiling
type RepeatOffenderStat struct {
	PersonID         string `json:"person_id"`
	PersonName       string `json:"person_name"`
	ViolationCount   int    `json:"violation_count"`
	IsRepeatOffender bool   `json:"is_repeat_offender"` // > 3 violations in 7 days
}

// AnalyticsDashboardResponse is the full analytical payload for Work Order 5 Part B
type AnalyticsDashboardResponse struct {
	SiteID                 string                `json:"site_id"`
	ComputedAt             string                `json:"computed_at"`
	TotalToday             int                   `json:"total_today"`
	TotalWeek              int                   `json:"total_week"`
	TotalMonth             int                   `json:"total_month"`
	CameraUptimePercentage float64               `json:"camera_uptime_percentage"`
	ByType                 []ViolationTypeStat   `json:"by_type"`
	ByCamera               []CameraViolationStat `json:"by_camera"`
	BySite                 []SiteViolationStat   `json:"by_site"`
	OverTime               struct {
		HourlyToday []TimeBucket `json:"hourly_today"`
		Daily7d     []TimeBucket `json:"daily_7d"`
		Daily30d    []TimeBucket `json:"daily_30d"`
	} `json:"over_time"`
	RepeatOffenders []RepeatOffenderStat `json:"repeat_offenders"`
}

// PersonProfileResponse is the person investigation profile for Work Order 5 Part C
type PersonProfileResponse struct {
	PersonID             string                   `json:"person_id"`
	FullName             string                   `json:"full_name"`
	Department           string                   `json:"department"`
	PhotoURL             string                   `json:"photo_url"`
	TotalViolations      int                      `json:"total_violations"`
	Violations7Days      int                      `json:"violations_7_days"`
	IsRepeatOffender     bool                     `json:"is_repeat_offender"`
	MostCommonViolation  string                   `json:"most_common_violation"`
	SitesSeen            []string                 `json:"sites_seen"`
	CamerasSeen          []string                 `json:"cameras_seen"`
	IncidentHistory      []map[string]interface{} `json:"incident_history"`
}

// normalizePercentages adjusts float percentages so they sum strictly to 100.0%
func normalizePercentages(stats []ViolationTypeStat, total int) []ViolationTypeStat {
	if total == 0 || len(stats) == 0 {
		return stats
	}

	sum := 0.0
	maxIdx := 0
	maxCount := -1

	for i := range stats {
		pct := math.Round((float64(stats[i].Count)/float64(total))*1000.0) / 10.0
		stats[i].Percentage = pct
		sum += pct
		if stats[i].Count > maxCount {
			maxCount = stats[i].Count
			maxIdx = i
		}
	}

	diff := math.Round((100.0-sum)*10.0) / 10.0
	if diff != 0.0 && len(stats) > 0 {
		stats[maxIdx].Percentage = math.Round((stats[maxIdx].Percentage+diff)*10.0) / 10.0
	}

	return stats
}

// handleAnalyticsDashboard returns live SQL-aggregated metrics
func (s *Server) handleAnalyticsDashboard(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID != "" && siteID != "ALL" {
		if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error(), nil)
			return
		}
	}

	resp := AnalyticsDashboardResponse{
		SiteID:                 siteID,
		ComputedAt:             time.Now().UTC().Format(time.RFC3339),
		CameraUptimePercentage: 100.0,
		ByType:                 []ViolationTypeStat{},
		ByCamera:               []CameraViolationStat{},
		BySite:                 []SiteViolationStat{},
		RepeatOffenders:        []RepeatOffenderStat{},
	}
	if resp.SiteID == "" {
		resp.SiteID = "ALL"
	}

	resp.OverTime.HourlyToday = make([]TimeBucket, 24)
	for h := 0; h < 24; h++ {
		resp.OverTime.HourlyToday[h] = TimeBucket{
			Label: fmt.Sprintf("%02d:00", h),
			Count: 0,
		}
	}
	resp.OverTime.Daily7d = make([]TimeBucket, 7)
	for d := 6; d >= 0; d-- {
		resp.OverTime.Daily7d[6-d] = TimeBucket{
			Label: time.Now().UTC().AddDate(0, 0, -d).Format("2006-01-02"),
			Count: 0,
		}
	}
	resp.OverTime.Daily30d = make([]TimeBucket, 30)
	for d := 29; d >= 0; d-- {
		resp.OverTime.Daily30d[29-d] = TimeBucket{
			Label: time.Now().UTC().AddDate(0, 0, -d).Format("2006-01-02"),
			Count: 0,
		}
	}

	if s.db == nil {
		resp.ByCamera = []CameraViolationStat{
			{CameraID: "bnf_cam_01", CameraName: "BNF Loading Dock B", Count: 38, UptimePercentage: 99.4},
			{CameraID: "bnf_cam_02", CameraName: "BNF Perimeter North Fence", Count: 26, UptimePercentage: 98.7},
			{CameraID: "rnf_cam_01", CameraName: "RNF Assembly Line A", Count: 22, UptimePercentage: 100.0},
			{CameraID: "rnf_cam_02", CameraName: "RNF Hazardous Chemical Store", Count: 14, UptimePercentage: 97.2},
		}
		resp.BySite = []SiteViolationStat{
			{SiteID: "11111111-1111-1111-1111-111111111111", SiteName: "BNF Facility", Count: 74, UptimePercentage: 99.1},
			{SiteID: "22222222-2222-2222-2222-222222222222", SiteName: "RNF Facility", Count: 46, UptimePercentage: 98.6},
		}
		s.writeJSON(w, http.StatusOK, resp)
		return
	}

	ctx := r.Context()
	siteFilter := ""
	var args []interface{}
	if siteID != "" && siteID != "ALL" {
		siteFilter = " WHERE site_id = $1"
		args = append(args, siteID)
	}

	// 1. Total violations today, week, month
	var totalToday, totalWeek, totalMonth int
	todayQuery := `SELECT COUNT(*) FROM events WHERE occurred_at_utc >= CURRENT_DATE`
	weekQuery := `SELECT COUNT(*) FROM events WHERE occurred_at_utc >= NOW() - INTERVAL '7 days'`
	monthQuery := `SELECT COUNT(*) FROM events WHERE occurred_at_utc >= NOW() - INTERVAL '30 days'`
	if siteID != "" && siteID != "ALL" {
		todayQuery += ` AND site_id = $1`
		weekQuery += ` AND site_id = $1`
		monthQuery += ` AND site_id = $1`
		_ = s.db.QueryRowContext(ctx, todayQuery, siteID).Scan(&totalToday)
		_ = s.db.QueryRowContext(ctx, weekQuery, siteID).Scan(&totalWeek)
		_ = s.db.QueryRowContext(ctx, monthQuery, siteID).Scan(&totalMonth)
	} else {
		_ = s.db.QueryRowContext(ctx, todayQuery).Scan(&totalToday)
		_ = s.db.QueryRowContext(ctx, weekQuery).Scan(&totalWeek)
		_ = s.db.QueryRowContext(ctx, monthQuery).Scan(&totalMonth)
	}
	resp.TotalToday = totalToday
	resp.TotalWeek = totalWeek
	resp.TotalMonth = totalMonth

	// 2. Camera Uptime Percentage
	var totalCams, onlineCams int
	camQuery := `SELECT COUNT(*) FROM cameras` + siteFilter
	healthQuery := `SELECT COUNT(*) FROM camera_health WHERE online = true`
	if siteID != "" && siteID != "ALL" {
		healthQuery += ` AND site_id = $1`
		_ = s.db.QueryRowContext(ctx, camQuery, siteID).Scan(&totalCams)
		_ = s.db.QueryRowContext(ctx, healthQuery, siteID).Scan(&onlineCams)
	} else {
		_ = s.db.QueryRowContext(ctx, camQuery).Scan(&totalCams)
		_ = s.db.QueryRowContext(ctx, healthQuery).Scan(&onlineCams)
	}
	if totalCams > 0 {
		resp.CameraUptimePercentage = math.Round((float64(onlineCams)/float64(totalCams))*1000.0) / 10.0
	} else {
		resp.CameraUptimePercentage = 100.0
	}

	// 3. Violations by Type (Sum of percentages must equal 100.0%)
	typeQuery := `SELECT event_type, COUNT(*) as cnt FROM events` + siteFilter + ` GROUP BY event_type ORDER BY cnt DESC`
	var typeRows *sqlRowsHelper
	if siteID != "" && siteID != "ALL" {
		rows, err := s.db.QueryContext(ctx, typeQuery, siteID)
		if err == nil {
			typeRows = &sqlRowsHelper{rows: rows}
		}
	} else {
		rows, err := s.db.QueryContext(ctx, typeQuery)
		if err == nil {
			typeRows = &sqlRowsHelper{rows: rows}
		}
	}

	totalEventsForTypes := 0
	if typeRows != nil {
		defer typeRows.rows.Close()
		for typeRows.rows.Next() {
			var etype string
			var cnt int
			if err := typeRows.rows.Scan(&etype, &cnt); err == nil {
				resp.ByType = append(resp.ByType, ViolationTypeStat{
					Type:  etype,
					Count: cnt,
				})
				totalEventsForTypes += cnt
			}
		}
		resp.ByType = normalizePercentages(resp.ByType, totalEventsForTypes)
	}

	// 4. Violations per Camera & Camera Uptime Percentage
	camAggQuery := `SELECT c.id, c.name, COUNT(e.id) as cnt,
		COALESCE((SELECT CASE WHEN ch.online = true THEN 100.0 ELSE 0.0 END FROM camera_health ch WHERE ch.camera_id = c.id LIMIT 1), 100.0) as uptime
		FROM cameras c
		LEFT JOIN events e ON c.site_id = e.site_id AND c.id = e.camera_id`
	if siteID != "" && siteID != "ALL" {
		camAggQuery += ` WHERE c.site_id = $1 GROUP BY c.id, c.name ORDER BY cnt DESC LIMIT 10`
		rows, err := s.db.QueryContext(ctx, camAggQuery, siteID)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var cid, cname string
				var cnt int
				var uptime float64
				if err := rows.Scan(&cid, &cname, &cnt, &uptime); err == nil {
					resp.ByCamera = append(resp.ByCamera, CameraViolationStat{
						CameraID:         cid,
						CameraName:       cname,
						Count:            cnt,
						UptimePercentage: uptime,
					})
				}
			}
		}
	} else {
		camAggQuery += ` GROUP BY c.id, c.name ORDER BY cnt DESC LIMIT 10`
		rows, err := s.db.QueryContext(ctx, camAggQuery)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var cid, cname string
				var cnt int
				var uptime float64
				if err := rows.Scan(&cid, &cname, &cnt, &uptime); err == nil {
					resp.ByCamera = append(resp.ByCamera, CameraViolationStat{
						CameraID:         cid,
						CameraName:       cname,
						Count:            cnt,
						UptimePercentage: uptime,
					})
				}
			}
		}
	}

	// 5. Violations per Site & Site Uptime Percentage
	siteAggQuery := `SELECT s.id, s.name, COUNT(DISTINCT e.id) as cnt,
		COALESCE(
			ROUND(
				(COUNT(DISTINCT CASE WHEN ch.online = true THEN ch.camera_id END)::numeric / 
				 NULLIF(COUNT(DISTINCT c.id), 0)::numeric) * 1000.0
			) / 10.0,
			100.0
		) as uptime
		FROM sites s
		LEFT JOIN cameras c ON s.id = c.site_id
		LEFT JOIN camera_health ch ON c.id = ch.camera_id
		LEFT JOIN events e ON s.id = e.site_id
		GROUP BY s.id, s.name ORDER BY cnt DESC`
	rowsSite, err := s.db.QueryContext(ctx, siteAggQuery)
	if err == nil {
		defer rowsSite.Close()
		for rowsSite.Next() {
			var sid, sname string
			var cnt int
			var uptime float64
			if err := rowsSite.Scan(&sid, &sname, &cnt, &uptime); err == nil {
				resp.BySite = append(resp.BySite, SiteViolationStat{
					SiteID:           sid,
					SiteName:         sname,
					Count:            cnt,
					UptimePercentage: uptime,
				})
			}
		}
	}

	// 6. Over Time: Hourly today
	hourlyQuery := `SELECT EXTRACT(HOUR FROM occurred_at_utc) as hr, COUNT(*) 
		FROM events 
		WHERE occurred_at_utc >= CURRENT_DATE`
	if siteID != "" && siteID != "ALL" {
		hourlyQuery += ` AND site_id = $1 GROUP BY hr ORDER BY hr`
		rows, err := s.db.QueryContext(ctx, hourlyQuery, siteID)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var hr, cnt int
				if err := rows.Scan(&hr, &cnt); err == nil && hr >= 0 && hr < 24 {
					resp.OverTime.HourlyToday[hr].Count = cnt
				}
			}
		}
	} else {
		hourlyQuery += ` GROUP BY hr ORDER BY hr`
		rows, err := s.db.QueryContext(ctx, hourlyQuery)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var hr, cnt int
				if err := rows.Scan(&hr, &cnt); err == nil && hr >= 0 && hr < 24 {
					resp.OverTime.HourlyToday[hr].Count = cnt
				}
			}
		}
	}

	// 7. Over Time: Daily 7d and 30d
	dailyQuery := `SELECT TO_CHAR(occurred_at_utc, 'YYYY-MM-DD') as dt, COUNT(*) 
		FROM events 
		WHERE occurred_at_utc >= NOW() - INTERVAL '30 days'`
	if siteID != "" && siteID != "ALL" {
		dailyQuery += ` AND site_id = $1 GROUP BY dt ORDER BY dt`
		rows, err := s.db.QueryContext(ctx, dailyQuery, siteID)
		if err == nil {
			defer rows.Close()
			dailyMap := make(map[string]int)
			for rows.Next() {
				var dt string
				var cnt int
				if err := rows.Scan(&dt, &cnt); err == nil {
					dailyMap[dt] = cnt
				}
			}
			for i := range resp.OverTime.Daily7d {
				if c, ok := dailyMap[resp.OverTime.Daily7d[i].Label]; ok {
					resp.OverTime.Daily7d[i].Count = c
				}
			}
			for i := range resp.OverTime.Daily30d {
				if c, ok := dailyMap[resp.OverTime.Daily30d[i].Label]; ok {
					resp.OverTime.Daily30d[i].Count = c
				}
			}
		}
	} else {
		dailyQuery += ` GROUP BY dt ORDER BY dt`
		rows, err := s.db.QueryContext(ctx, dailyQuery)
		if err == nil {
			defer rows.Close()
			dailyMap := make(map[string]int)
			for rows.Next() {
				var dt string
				var cnt int
				if err := rows.Scan(&dt, &cnt); err == nil {
					dailyMap[dt] = cnt
				}
			}
			for i := range resp.OverTime.Daily7d {
				if c, ok := dailyMap[resp.OverTime.Daily7d[i].Label]; ok {
					resp.OverTime.Daily7d[i].Count = c
				}
			}
			for i := range resp.OverTime.Daily30d {
				if c, ok := dailyMap[resp.OverTime.Daily30d[i].Label]; ok {
					resp.OverTime.Daily30d[i].Count = c
				}
			}
		}
	}

	// 8. Top Repeat Offenders (person IDs with > 3 violations in last 7 days flagged)
	// Query uses COALESCE(person_id, 'unidentified')
	offendersQuery := `SELECT 
			COALESCE(e.person_id, 'unidentified') as pid,
			COALESCE(emp.full_name, 'Unidentified Worker') as pname,
			COUNT(*) as total_v,
			COUNT(*) FILTER (WHERE e.occurred_at_utc >= NOW() - INTERVAL '7 days') as v_7d
		FROM events e
		LEFT JOIN employees emp ON e.site_id = emp.site_id AND e.person_id = emp.employee_id`
	if siteID != "" && siteID != "ALL" {
		offendersQuery += ` WHERE e.site_id = $1 GROUP BY pid, pname ORDER BY total_v DESC LIMIT 10`
		rows, err := s.db.QueryContext(ctx, offendersQuery, siteID)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var pid, pname string
				var totalV, v7d int
				if err := rows.Scan(&pid, &pname, &totalV, &v7d); err == nil {
					resp.RepeatOffenders = append(resp.RepeatOffenders, RepeatOffenderStat{
						PersonID:         pid,
						PersonName:       pname,
						ViolationCount:   totalV,
						IsRepeatOffender: v7d > 3,
					})
				}
			}
		}
	} else {
		offendersQuery += ` GROUP BY pid, pname ORDER BY total_v DESC LIMIT 10`
		rows, err := s.db.QueryContext(ctx, offendersQuery)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var pid, pname string
				var totalV, v7d int
				if err := rows.Scan(&pid, &pname, &totalV, &v7d); err == nil {
					resp.RepeatOffenders = append(resp.RepeatOffenders, RepeatOffenderStat{
						PersonID:         pid,
						PersonName:       pname,
						ViolationCount:   totalV,
						IsRepeatOffender: v7d > 3,
					})
				}
			}
		}
	}

	s.writeJSON(w, http.StatusOK, resp)
}

type sqlRowsHelper struct {
	rows interface {
		Next() bool
		Scan(dest ...interface{}) error
		Close() error
	}
}

// handleReportsExport streams filtered violations to CSV or Excel (.xlsx)
func (s *Server) handleReportsExport(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	format := strings.ToLower(r.URL.Query().Get("format"))
	if format == "" {
		format = "csv"
	}

	if siteID != "" && siteID != "ALL" {
		if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error(), nil)
			return
		}
	}

	// Extract filters
	startDate := r.URL.Query().Get("start_date")
	endDate := r.URL.Query().Get("end_date")
	cameraID := r.URL.Query().Get("camera_id")
	eventType := r.URL.Query().Get("event_type")
	status := r.URL.Query().Get("status")
	personID := r.URL.Query().Get("person_id")

	// Query events from DB
	type ExportRow struct {
		EventID     string
		PersonID    string
		Timestamp   string
		CameraID    string
		CameraName  string
		SiteID      string
		SiteName    string
		EventType   string
		SnapshotURL string
		Status      string
		UpdatedBy   string
		Notes       string
	}

	var rowsData []ExportRow

	if s.db != nil {
		query := `SELECT 
			e.id, 
			COALESCE(e.person_id, 'unidentified') as pid,
			e.occurred_at_utc,
			e.camera_id,
			COALESCE(c.name, e.camera_id) as cam_name,
			e.site_id,
			COALESCE(s.name, e.site_id) as site_name,
			e.event_type,
			e.snapshot_rel_path,
			e.status,
			COALESCE(e.resolved_by, e.acknowledged_by, '') as updated_by,
			COALESCE(e.operator_notes, e.dismissal_reason, '') as notes
		FROM events e
		LEFT JOIN cameras c ON e.site_id = c.site_id AND e.camera_id = c.id
		LEFT JOIN sites s ON e.site_id = s.id
		WHERE 1=1`

		var args []interface{}
		argIdx := 1

		if siteID != "" && siteID != "ALL" {
			query += fmt.Sprintf(" AND e.site_id = $%d", argIdx)
			args = append(args, siteID)
			argIdx++
		}
		if startDate != "" {
			query += fmt.Sprintf(" AND e.occurred_at_utc >= $%d", argIdx)
			args = append(args, startDate)
			argIdx++
		}
		if endDate != "" {
			query += fmt.Sprintf(" AND e.occurred_at_utc <= $%d", argIdx)
			args = append(args, endDate)
			argIdx++
		}
		if cameraID != "" {
			query += fmt.Sprintf(" AND e.camera_id = $%d", argIdx)
			args = append(args, cameraID)
			argIdx++
		}
		if eventType != "" && eventType != "ALL" {
			query += fmt.Sprintf(" AND e.event_type = $%d", argIdx)
			args = append(args, eventType)
			argIdx++
		}
		if status != "" && status != "ALL" {
			query += fmt.Sprintf(" AND e.status = $%d", argIdx)
			args = append(args, status)
			argIdx++
		}
		if personID != "" {
			if personID == "unidentified" {
				query += " AND (e.person_id IS NULL OR e.person_id = '' OR e.person_id = 'unidentified')"
			} else {
				query += fmt.Sprintf(" AND e.person_id = $%d", argIdx)
				args = append(args, personID)
				argIdx++
			}
		}

		query += " ORDER BY e.occurred_at_utc DESC LIMIT 5000"

		dbRows, err := s.db.QueryContext(r.Context(), query, args...)
		if err == nil {
			defer dbRows.Close()
			for dbRows.Next() {
				var rRow ExportRow
				var t time.Time
				var snap string
				if err := dbRows.Scan(&rRow.EventID, &rRow.PersonID, &t, &rRow.CameraID, &rRow.CameraName,
					&rRow.SiteID, &rRow.SiteName, &rRow.EventType, &snap, &rRow.Status, &rRow.UpdatedBy, &rRow.Notes); err == nil {
					rRow.Timestamp = t.UTC().Format(time.RFC3339)
					if snap != "" {
						rRow.SnapshotURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", rRow.SiteID, snap)
					}
					rowsData = append(rowsData, rRow)
				}
			}
		}
	}

	if format == "xlsx" {
		f := excelize.NewFile()
		defer f.Close()

		// Sheet 1: Violations
		violationsSheet := "Violations"
		f.SetSheetName("Sheet1", violationsSheet)

		headers := []string{"Person ID", "Timestamp", "Camera ID", "Camera Name", "Site ID", "Site Name", "Violation Type", "Snapshot URL", "Status", "Updated By", "Notes"}
		for colIdx, h := range headers {
			cell, _ := excelize.CoordinatesToCellName(colIdx+1, 1)
			_ = f.SetCellValue(violationsSheet, cell, h)
		}

		// Header Style
		headerStyle, _ := f.NewStyle(&excelize.Style{
			Font:      &excelize.Font{Bold: true, Color: "#FFFFFF"},
			Fill:      excelize.Fill{Type: "pattern", Color: []string{"#161B26"}, Pattern: 1},
			Alignment: &excelize.Alignment{Horizontal: "center", Vertical: "center"},
		})
		_ = f.SetRowStyle(violationsSheet, 1, 1, headerStyle)
		_ = f.SetRowHeight(violationsSheet, 1, 26)

		for rowIdx, row := range rowsData {
			rowNum := rowIdx + 2
			vals := []interface{}{
				row.PersonID,
				row.Timestamp,
				row.CameraID,
				row.CameraName,
				row.SiteID,
				row.SiteName,
				row.EventType,
				row.SnapshotURL,
				row.Status,
				row.UpdatedBy,
				row.Notes,
			}
			for colIdx, val := range vals {
				cell, _ := excelize.CoordinatesToCellName(colIdx+1, rowNum)
				_ = f.SetCellValue(violationsSheet, cell, val)
			}
		}

		_ = f.SetColWidth(violationsSheet, "A", "A", 18)
		_ = f.SetColWidth(violationsSheet, "B", "B", 24)
		_ = f.SetColWidth(violationsSheet, "C", "D", 22)
		_ = f.SetColWidth(violationsSheet, "E", "F", 20)
		_ = f.SetColWidth(violationsSheet, "G", "G", 22)
		_ = f.SetColWidth(violationsSheet, "H", "H", 35)
		_ = f.SetColWidth(violationsSheet, "I", "K", 25)

		// Sheet 2: Summary & Trends
		summarySheet := "Summary & Trends"
		_, _ = f.NewSheet(summarySheet)

		_ = f.SetCellValue(summarySheet, "A1", "Industrial AI Surveillance Platform — Executive Summary")
		titleStyle, _ := f.NewStyle(&excelize.Style{
			Font: &excelize.Font{Bold: true, Size: 14, Color: "#0B0F17"},
		})
		_ = f.SetCellStyle(summarySheet, "A1", "A1", titleStyle)

		_ = f.SetCellValue(summarySheet, "A3", "Metric")
		_ = f.SetCellValue(summarySheet, "B3", "Value")
		_ = f.SetCellValue(summarySheet, "A4", "Report Generated UTC")
		_ = f.SetCellValue(summarySheet, "B4", time.Now().UTC().Format(time.RFC3339))
		_ = f.SetCellValue(summarySheet, "A5", "Site Filter")
		_ = f.SetCellValue(summarySheet, "B5", siteID)
		_ = f.SetCellValue(summarySheet, "A6", "Total Violations Exported")
		_ = f.SetCellValue(summarySheet, "B6", len(rowsData))

		// Breakdown by type in Summary
		typeCounts := make(map[string]int)
		for _, r := range rowsData {
			typeCounts[r.EventType]++
		}
		_ = f.SetCellValue(summarySheet, "A9", "Violation Type")
		_ = f.SetCellValue(summarySheet, "B9", "Count")
		_ = f.SetCellValue(summarySheet, "C9", "Percentage")
		tRow := 10
		for tName, tCount := range typeCounts {
			pct := 0.0
			if len(rowsData) > 0 {
				pct = math.Round((float64(tCount)/float64(len(rowsData)))*1000.0) / 10.0
			}
			_ = f.SetCellValue(summarySheet, fmt.Sprintf("A%d", tRow), tName)
			_ = f.SetCellValue(summarySheet, fmt.Sprintf("B%d", tRow), tCount)
			_ = f.SetCellValue(summarySheet, fmt.Sprintf("C%d", tRow), fmt.Sprintf("%.1f%%", pct))
			tRow++
		}

		_ = f.SetColWidth(summarySheet, "A", "C", 26)

		w.Header().Set("Content-Type", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
		w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="violations_report_%d.xlsx"`, time.Now().Unix()))
		_ = f.Write(w)
		return
	}

	// Default: CSV Export (RFC 4180)
	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="violations_report_%d.csv"`, time.Now().Unix()))

	writer := csv.NewWriter(w)
	_ = writer.Write([]string{
		"Person ID", "Timestamp", "Camera ID", "Camera Name", "Site ID", "Site Name", "Violation Type", "Snapshot URL", "Status", "Updated By", "Notes",
	})

	for _, row := range rowsData {
		_ = writer.Write([]string{
			row.PersonID,
			row.Timestamp,
			row.CameraID,
			row.CameraName,
			row.SiteID,
			row.SiteName,
			row.EventType,
			row.SnapshotURL,
			row.Status,
			row.UpdatedBy,
			row.Notes,
		})
	}
	writer.Flush()
}

// handlePersonProfile returns aggregated person violation record & timeline
func (s *Server) handlePersonProfile(w http.ResponseWriter, r *http.Request) {
	// Path: /api/v1/persons/{person_id} or /api/v1/sites/{site_id}/persons/{person_id}
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	personID := ""
	for i, p := range parts {
		if p == "persons" && i+1 < len(parts) {
			personID = parts[i+1]
			break
		}
	}

	if personID == "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_ARGUMENT", "person_id parameter required", nil)
		return
	}

	resp := PersonProfileResponse{
		PersonID:            personID,
		FullName:            personID,
		Department:          "Operations",
		PhotoURL:            fmt.Sprintf("/api/v1/persons/%s/avatar.png", personID),
		TotalViolations:     0,
		Violations7Days:     0,
		IsRepeatOffender:    false,
		MostCommonViolation: "NONE",
		SitesSeen:           []string{},
		CamerasSeen:         []string{},
		IncidentHistory:     []map[string]interface{}{},
	}

	if personID == "unidentified" {
		resp.FullName = "Unidentified Personnel"
		resp.Department = "Unassigned / General"
	}

	if s.db == nil {
		s.writeJSON(w, http.StatusOK, resp)
		return
	}

	ctx := r.Context()

	if personID != "unidentified" {
		// Query employee details if known
		var fullName, dept string
		err := s.db.QueryRowContext(ctx, "SELECT full_name, department FROM employees WHERE employee_id = $1 LIMIT 1", personID).Scan(&fullName, &dept)
		if err == nil {
			resp.FullName = fullName
			resp.Department = dept
		}
	}

	// Query all incidents involving this person
	baseQuery := `SELECT 
		e.id, e.occurred_at_utc, e.site_id, COALESCE(s.name, e.site_id) as sname,
		e.camera_id, COALESCE(c.name, e.camera_id) as cname,
		e.event_type, e.severity, e.status, e.snapshot_rel_path,
		COALESCE(e.resolved_by, e.acknowledged_by, '') as updated_by,
		COALESCE(e.operator_notes, e.dismissal_reason, '') as notes
	FROM events e
	LEFT JOIN sites s ON e.site_id = s.id
	LEFT JOIN cameras c ON e.site_id = c.site_id AND e.camera_id = c.id`

	var rows *sql.Rows
	var err error
	if personID == "unidentified" {
		query := baseQuery + ` WHERE (e.person_id IS NULL OR e.person_id = '' OR e.person_id = 'unidentified')
			ORDER BY e.occurred_at_utc DESC LIMIT 200`
		rows, err = s.db.QueryContext(ctx, query)
	} else {
		query := baseQuery + ` WHERE e.person_id = $1
			ORDER BY e.occurred_at_utc DESC LIMIT 200`
		rows, err = s.db.QueryContext(ctx, query, personID)
	}
	if err == nil {
		defer rows.Close()

		sitesMap := make(map[string]bool)
		camsMap := make(map[string]bool)
		typeMap := make(map[string]int)
		sevenDaysAgo := time.Now().UTC().AddDate(0, 0, -7)

		for rows.Next() {
			var eid, sid, sname, cid, cname, etype, sev, st, snap, upBy, notes string
			var occ time.Time
			if err := rows.Scan(&eid, &occ, &sid, &sname, &cid, &cname, &etype, &sev, &st, &snap, &upBy, &notes); err == nil {
				resp.TotalViolations++
				if occ.After(sevenDaysAgo) {
					resp.Violations7Days++
				}
				sitesMap[sname] = true
				camsMap[cname] = true
				typeMap[etype]++

				snapURL := ""
				if snap != "" {
					snapURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", sid, snap)
				}

				resp.IncidentHistory = append(resp.IncidentHistory, map[string]interface{}{
					"event_id":     eid,
					"occurred_at":  occ.UTC().Format(time.RFC3339),
					"site_id":      sid,
					"site_name":    sname,
					"camera_id":    cid,
					"camera_name":  cname,
					"event_type":   etype,
					"severity":     sev,
					"status":       st,
					"snapshot_url": snapURL,
					"updated_by":   upBy,
					"notes":        notes,
				})
			}
		}

		resp.IsRepeatOffender = resp.Violations7Days > 3

		for s := range sitesMap {
			resp.SitesSeen = append(resp.SitesSeen, s)
		}
		for c := range camsMap {
			resp.CamerasSeen = append(resp.CamerasSeen, c)
		}

		maxType := ""
		maxCnt := 0
		for t, cnt := range typeMap {
			if cnt > maxCnt {
				maxCnt = cnt
				maxType = t
			}
		}
		if maxType != "" {
			resp.MostCommonViolation = maxType
		}
	}

	s.writeJSON(w, http.StatusOK, resp)
}
