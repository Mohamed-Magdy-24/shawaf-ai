package httpapi

import (
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"math"
	"net/http"
	"sort"
	"time"
)

// Violation represents a workplace safety / rule violation record in the system
// The repeat offender rule lives here once; the dashboard response carries it so the UI
// labels never repeat the numbers.
const (
	repeatOffenderThreshold  = 3 // more than this many violations ...
	repeatOffenderWindowDays = 7 // ... inside this many days
)

// handleAnalyticsDashboard returns dense, CRM-grade analytics fed strictly by live database queries
func (s *Server) handleAnalyticsDashboard(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	targetSites, err := s.resolveRequestedSites(r, siteID)
	if err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	resp := AnalyticsDashboardResponse{
		SiteID:                 siteID,
		ComputedAt:             time.Now().UTC().Format(time.RFC3339),
		TotalToday:             0,
		TotalWeek:              0,
		TotalMonth:             0,
		DetectionRate:          0.0,
		FalsePositiveRate:      0.0,
		ResolutionRate:         0.0,
		CameraUptimePercentage: nil,
		ByType:                 []ViolationTypeStat{},
		ByStatus:               []ViolationStatusStat{},
		ByCamera:               []CameraViolationStat{},
		BySite:                 []SiteViolationStat{},
		RepeatOffenders:        []RepeatOffenderStat{},
		MostActiveCameras:      []CameraViolationStat{},
		RecentViolations:       []Violation{},
	}
	resp.RepeatOffenderRule.Threshold = repeatOffenderThreshold
	resp.RepeatOffenderRule.WindowDays = repeatOffenderWindowDays
	if resp.SiteID == "" {
		if len(targetSites) == 1 {
			resp.SiteID = targetSites[0]
		} else {
			resp.SiteID = "ALL"
		}
	}

	// Initialize time buckets to 0
	resp.OverTime.HourlyToday = make([]TimeBucket, 24)
	for h := 0; h < 24; h++ {
		resp.OverTime.HourlyToday[h] = TimeBucket{
			Label: fmt.Sprintf("%02d:00", h),
			Count: 0,
		}
	}
	// Daily labels follow the site's own calendar day (first site when several).
	labelLoc := time.UTC
	if s.siteStore != nil && len(targetSites) > 0 {
		labelLoc = s.siteLocation(r.Context(), targetSites[0])
	}
	resp.OverTime.Daily7d = make([]TimeBucket, 7)
	for d := 6; d >= 0; d-- {
		resp.OverTime.Daily7d[6-d] = TimeBucket{
			Label: time.Now().In(labelLoc).AddDate(0, 0, -d).Format("2006-01-02"),
			Count: 0,
		}
	}
	resp.OverTime.Daily30d = make([]TimeBucket, 30)
	for d := 29; d >= 0; d-- {
		resp.OverTime.Daily30d[29-d] = TimeBucket{
			Label: time.Now().In(labelLoc).AddDate(0, 0, -d).Format("2006-01-02"),
			Count: 0,
		}
	}

	// If database is nil, return gracefully with standard empty state
	if s.violationAgg == nil || s.cameraAdmin == nil || s.siteStore == nil || s.employees == nil {
		s.writeJSON(w, http.StatusOK, resp)
		return
	}

	ctx := r.Context()

	// Custom Range Selector support
	customStartDateStr := r.URL.Query().Get("start_date")
	customEndDateStr := r.URL.Query().Get("end_date")
	var customStart, customEnd time.Time
	hasCustomRange := false

	parseTimeParam := parseExportTime

	if (customStartDateStr != "") != (customEndDateStr != "") ||
		(customStartDateStr != "" && !validExportTimes(customStartDateStr, customEndDateStr)) {
		s.writeError(w, http.StatusBadRequest, "INVALID_RANGE", "start_date and end_date must both be valid dates.", nil)
		return
	}
	if customStartDateStr != "" && customEndDateStr != "" {
		if t1, ok1 := parseTimeParam(customStartDateStr); ok1 {
			if t2, ok2 := parseTimeParam(customEndDateStr); ok2 {
				if t2.Before(t1) {
					t1, t2 = t2, t1
				}
				if len(customEndDateStr) == 10 {
					t2 = t2.Add(23*time.Hour + 59*time.Minute + 59*time.Second)
				}
				if t2.Sub(t1) > maxAnalyticsRange {
					s.writeError(w, http.StatusBadRequest, "RANGE_TOO_LARGE", "The custom range can be at most 366 days.", nil)
					return
				}
				customStart = t1
				customEnd = t2
				hasCustomRange = true
			}
		}
	}

	customFrom, customTo := time.Time{}, time.Time{}
	if hasCustomRange {
		customFrom, customTo = customStart, customEnd
	}
	customMap := make(map[string]int)
	var customBucketOrder []string
	if hasCustomRange {
		diff := customEnd.Sub(customStart)
		if diff <= 48*time.Hour {
			cursor := time.Date(customStart.Year(), customStart.Month(), customStart.Day(), customStart.Hour(), 0, 0, 0, time.UTC)
			for !cursor.After(customEnd) {
				lbl := cursor.Format("2006-01-02 15:00")
				customBucketOrder = append(customBucketOrder, lbl)
				cursor = cursor.Add(time.Hour)
			}
		} else {
			cursor := time.Date(customStart.Year(), customStart.Month(), customStart.Day(), 0, 0, 0, 0, time.UTC)
			endDateDay := time.Date(customEnd.Year(), customEnd.Month(), customEnd.Day(), 0, 0, 0, 0, time.UTC)
			for !cursor.After(endDateDay) {
				lbl := cursor.Format("2006-01-02")
				customBucketOrder = append(customBucketOrder, lbl)
				cursor = cursor.AddDate(0, 0, 1)
			}
		}
	}

	totalToday := 0
	totalWeek := 0
	totalMonth := 0
	totalViolationsAllTime := 0
	statusCounts := make(map[string]int)
	typeCounts := make(map[string]int)
	camCountMap := make(map[string]int)
	siteCountMap := make(map[string]int)
	dailyMap := make(map[string]int)
	hourlyMap := make(map[int]int)

	type offenderAgg struct {
		name    string
		total   int
		seven7d int
	}
	offenderMap := make(map[string]*offenderAgg)
	var recentList []Violation

	now := time.Now().UTC()
	sevenDaysAgo := now.AddDate(0, 0, -repeatOffenderWindowDays)
	thirtyDaysAgo := now.AddDate(0, 0, -30)

	// Query each site with tenant transaction to enforce RLS
	for _, sid := range targetSites {
		// "Today" and the hourly profile follow the site's own timezone.
		siteLoc := s.siteLocation(ctx, sid)
		nowLocal := now.In(siteLoc)
		siteTodayStart := time.Date(nowLocal.Year(), nowLocal.Month(), nowLocal.Day(), 0, 0, 0, 0, siteLoc)
		agg, queryErr := s.violationAgg.AggregateViolations(ctx, sid, ports.ViolationAggregateQuery{
			TimeZone: siteLoc.String(), TodayStart: siteTodayStart, WeekStart: sevenDaysAgo, MonthStart: thirtyDaysAgo,
			WeekStartForOffenders: sevenDaysAgo, CustomFrom: customFrom, CustomTo: customTo,
			CustomHourly: hasCustomRange && customEnd.Sub(customStart) <= 48*time.Hour,
		})
		if queryErr == nil {
			var recent []ports.ViolationRecord
			recent, queryErr = s.violationAgg.RecentViolations(ctx, sid, 20)
			for _, rec := range recent {
				recentList = append(recentList, violationFromRecord(rec))
			}
		}
		if queryErr != nil {
			s.writeError(w, 500, "QUERY_FAILED", "failed to read persisted analytics data", nil)
			return
		}
		totalViolationsAllTime += agg.Total
		totalToday += agg.Today
		totalWeek += agg.Week
		totalMonth += agg.Month
		for h, c := range agg.Hourly {
			hourlyMap[h] += c
		}
		for k, c := range agg.Daily {
			dailyMap[k] += c
		}
		for k, c := range agg.Custom {
			customMap[k] += c
		}
		for k, c := range agg.Status {
			statusCounts[k] += c
		}
		for k, c := range agg.Type {
			typeCounts[k] += c
		}
		for k, c := range agg.Camera {
			camCountMap[k] += c
		}
		siteCountMap[sid] += agg.Total
		for k, o := range agg.Offenders {
			if _, ok := offenderMap[k]; !ok {
				offenderMap[k] = &offenderAgg{name: k}
			}
			offenderMap[k].total += o.Total
			offenderMap[k].seven7d += o.InWindow
		}
	}

	resp.TotalToday = totalToday
	resp.TotalWeek = totalWeek
	resp.TotalMonth = totalMonth

	// Populate Time-Series
	for h := 0; h < 24; h++ {
		resp.OverTime.HourlyToday[h].Count = hourlyMap[h]
	}
	for i := range resp.OverTime.Daily7d {
		lbl := resp.OverTime.Daily7d[i].Label
		resp.OverTime.Daily7d[i].Count = dailyMap[lbl]
	}
	for i := range resp.OverTime.Daily30d {
		lbl := resp.OverTime.Daily30d[i].Label
		resp.OverTime.Daily30d[i].Count = dailyMap[lbl]
	}
	if hasCustomRange {
		resp.OverTime.Custom = make([]TimeBucket, len(customBucketOrder))
		for i, lbl := range customBucketOrder {
			resp.OverTime.Custom[i] = TimeBucket{
				Label: lbl,
				Count: customMap[lbl],
			}
		}
	}

	// Violation Status Breakdown & Rates
	resolvedCount := statusCounts["RESOLVED"]
	falsePositiveCount := statusCounts["FALSE_POSITIVE"] + statusCounts["DISMISSED"]
	activeStatuses := []string{"NEW", "ACKNOWLEDGED", "RESOLVED", "FALSE_POSITIVE"}
	for _, st := range activeStatuses {
		cnt := statusCounts[st]
		if cnt > 0 {
			resp.ByStatus = append(resp.ByStatus, ViolationStatusStat{
				Status: st,
				Count:  cnt,
			})
		}
	}
	resp.ByStatus = normalizeStatusPercentages(resp.ByStatus, totalViolationsAllTime)

	if totalViolationsAllTime > 0 {
		resp.ResolutionRate = math.Round((float64(resolvedCount)/float64(totalViolationsAllTime))*1000.0) / 10.0
		resp.FalsePositiveRate = math.Round((float64(falsePositiveCount)/float64(totalViolationsAllTime))*1000.0) / 10.0
		validDetections := totalViolationsAllTime - falsePositiveCount
		if validDetections < 0 {
			validDetections = 0
		}
		resp.DetectionRate = math.Round((float64(validDetections)/float64(totalViolationsAllTime))*1000.0) / 10.0
	}

	// Violation Type Breakdown
	for tName, tCnt := range typeCounts {
		resp.ByType = append(resp.ByType, ViolationTypeStat{
			Type:  tName,
			Count: tCnt,
		})
	}
	resp.ByType = normalizePercentages(resp.ByType, totalViolationsAllTime)

	// Camera Uptime & Hit Rate
	totalSystemCams := 0
	onlineSystemCams := 0

	for _, sid := range targetSites {
		camRows, queryErr := s.cameraAdmin.CameraUptime(ctx, sid)
		for _, cr := range camRows {
			cid, cname := cr.CameraID, cr.Name
			var uptime *float64
			if cr.Online != nil {
				totalSystemCams++
				value := 0.0
				if *cr.Online {
					onlineSystemCams++
					value = 100.0
				}
				uptime = &value
			}
			cnt := camCountMap[cid]
			hitRate := 0.0
			if totalViolationsAllTime > 0 {
				hitRate = math.Round((float64(cnt)/float64(totalViolationsAllTime))*1000.0) / 10.0
			}
			cStat := CameraViolationStat{CameraID: cid, CameraName: cname, Count: cnt, HitRate: hitRate, UptimePercentage: uptime}
			resp.ByCamera = append(resp.ByCamera, cStat)
			resp.MostActiveCameras = append(resp.MostActiveCameras, cStat)
		}
		if queryErr != nil {
			s.writeError(w, 500, "QUERY_FAILED", "failed to read persisted analytics data", nil)
			return
		}
	}

	if totalSystemCams > 0 {
		value := math.Round((float64(onlineSystemCams)/float64(totalSystemCams))*1000.0) / 10.0
		resp.CameraUptimePercentage = &value
	} else {
		resp.CameraUptimePercentage = nil
	}

	// Site Breakdown
	for _, sid := range targetSites {
		sName := sid
		if nameVal := s.siteStore.SiteName(ctx, sid); nameVal != "" {
			sName = nameVal
		}
		sCnt := siteCountMap[sid]
		resp.BySite = append(resp.BySite, SiteViolationStat{
			SiteID:           sid,
			SiteName:         sName,
			Count:            sCnt,
			UptimePercentage: resp.CameraUptimePercentage,
		})
	}

	// Lookup names for Repeat Offenders
	for pid, data := range offenderMap {
		if pid != "unidentified" {
			// employees is protected by row level security: it can only be read inside a
			// site-scoped transaction, so look the person up site by site.
			for _, sid := range targetSites {
				fullName := s.employees.EmployeeName(ctx, sid, pid)
				if fullName != "" {
					data.name = fullName
					break
				}
			}
		} else {
			data.name = "Unidentified Personnel"
		}
		resp.RepeatOffenders = append(resp.RepeatOffenders, RepeatOffenderStat{
			PersonID:         pid,
			PersonName:       data.name,
			ViolationCount:   data.total,
			Violations7d:     data.seven7d,
			IsRepeatOffender: data.seven7d > repeatOffenderThreshold,
		})
	}

	// Top repeat offenders sorted by count descending, then person ID ascending
	sort.Slice(resp.RepeatOffenders, func(i, j int) bool {
		if resp.RepeatOffenders[i].ViolationCount != resp.RepeatOffenders[j].ViolationCount {
			return resp.RepeatOffenders[i].ViolationCount > resp.RepeatOffenders[j].ViolationCount
		}
		return resp.RepeatOffenders[i].PersonID < resp.RepeatOffenders[j].PersonID
	})

	// Most active cameras sorted by count descending, then camera ID ascending
	sort.Slice(resp.MostActiveCameras, func(i, j int) bool {
		if resp.MostActiveCameras[i].Count != resp.MostActiveCameras[j].Count {
			return resp.MostActiveCameras[i].Count > resp.MostActiveCameras[j].Count
		}
		return resp.MostActiveCameras[i].CameraID < resp.MostActiveCameras[j].CameraID
	})

	// Recent violations sorted globally across all sites by created_at DESC (top 20)
	sort.Slice(recentList, func(i, j int) bool {
		return recentList[i].CreatedAt > recentList[j].CreatedAt
	})
	if len(recentList) > 20 {
		resp.RecentViolations = recentList[:20]
	} else {
		resp.RecentViolations = recentList
	}
	s.writeJSON(w, http.StatusOK, resp)
}
