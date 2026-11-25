package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"sort"
	"time"
)

var errUnknownCamera = errors.New("unknown camera")

// Violation represents a workplace safety / rule violation record in the system
// The repeat offender rule lives here once; the dashboard response carries it so the UI
// labels never repeat the numbers.
const (
	repeatOffenderThreshold  = 3 // more than this many violations ...
	repeatOffenderWindowDays = 7 // ... inside this many days
)

type Violation struct {
	ID             string  `json:"id"`
	PersonID       *string `json:"person_id"`
	IncidentID     *string `json:"incident_id"`
	CameraID       string  `json:"camera_id"`
	CameraName     string  `json:"camera_name,omitempty"`
	SiteID         string  `json:"site_id"`
	SiteName       string  `json:"site_name,omitempty"`
	Type           string  `json:"type"`
	SnapshotPath   string  `json:"snapshot_path"`
	Status         string  `json:"status"` // NEW, ACKNOWLEDGED, RESOLVED, FALSE_POSITIVE
	Notes          string  `json:"notes"`
	CreatedAt      string  `json:"created_at"`
	UpdatedAt      string  `json:"updated_at"`
	AcknowledgedBy *string `json:"acknowledged_by"`
	AcknowledgedAt *string `json:"acknowledged_at"`
	ResolvedBy     *string `json:"resolved_by"`
	ResolvedAt     *string `json:"resolved_at"`
}

// ViolationTypeStat holds violation type count and normalized percentage summing strictly to 100.0%
type ViolationTypeStat struct {
	Type       string  `json:"type"`
	Count      int     `json:"count"`
	Percentage float64 `json:"percentage"`
}

// ViolationStatusStat holds violation status breakdown and normalized percentage summing strictly to 100.0%
type ViolationStatusStat struct {
	Status     string  `json:"status"`
	Count      int     `json:"count"`
	Percentage float64 `json:"percentage"`
}

// CameraViolationStat holds camera-specific incident counts, hit rate, and uptime percentage
type CameraViolationStat struct {
	CameraID         string   `json:"camera_id"`
	CameraName       string   `json:"camera_name"`
	Count            int      `json:"count"`
	HitRate          float64  `json:"hit_rate"`
	UptimePercentage *float64 `json:"uptime_percentage"`
}

// SiteViolationStat holds site-specific incident counts and uptime percentage
type SiteViolationStat struct {
	SiteID           string   `json:"site_id"`
	SiteName         string   `json:"site_name"`
	Count            int      `json:"count"`
	UptimePercentage *float64 `json:"uptime_percentage"`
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
	Department       string `json:"department"`
	Violations7d     int    `json:"violations_7d"`
	ViolationCount   int    `json:"violation_count"`
	IsRepeatOffender bool   `json:"is_repeat_offender"` // > 3 violations in 7 days
}

// AnalyticsDashboardResponse is the full analytical payload for CRM-grade dashboard
type AnalyticsDashboardResponse struct {
	SiteID                 string                `json:"site_id"`
	ComputedAt             string                `json:"computed_at"`
	TotalToday             int                   `json:"total_today"`
	TotalWeek              int                   `json:"total_week"`
	TotalMonth             int                   `json:"total_month"`
	DetectionRate          float64               `json:"detection_rate"`
	FalsePositiveRate      float64               `json:"false_positive_rate"`
	ResolutionRate         float64               `json:"resolution_rate"`
	CameraUptimePercentage *float64              `json:"camera_uptime_percentage"`
	ByType                 []ViolationTypeStat   `json:"by_type"`
	ByStatus               []ViolationStatusStat `json:"by_status"`
	ByCamera               []CameraViolationStat `json:"by_camera"`
	BySite                 []SiteViolationStat   `json:"by_site"`
	OverTime               struct {
		HourlyToday []TimeBucket `json:"hourly_today"`
		Daily7d     []TimeBucket `json:"daily_7d"`
		Daily30d    []TimeBucket `json:"daily_30d"`
		Custom      []TimeBucket `json:"custom,omitempty"`
	} `json:"over_time"`
	RepeatOffenderRule struct {
		Threshold  int `json:"threshold"`
		WindowDays int `json:"window_days"`
	} `json:"repeat_offender_rule"`
	RepeatOffenders   []RepeatOffenderStat  `json:"repeat_offenders"`
	MostActiveCameras []CameraViolationStat `json:"most_active_cameras"`
	RecentViolations  []Violation           `json:"recent_violations"`
}

// PersonProfileResponse is the person investigation profile
type PersonProfileResponse struct {
	PersonID            string                   `json:"person_id"`
	FullName            string                   `json:"full_name"`
	Department          string                   `json:"department"`
	PhotoURL            string                   `json:"photo_url"`
	TotalViolations     int                      `json:"total_violations"`
	Violations7Days     int                      `json:"violations_7_days"`
	IsRepeatOffender    bool                     `json:"is_repeat_offender"`
	MostCommonViolation string                   `json:"most_common_violation"`
	SitesSeen           []string                 `json:"sites_seen"`
	CamerasSeen         []string                 `json:"cameras_seen"`
	IncidentHistory     []map[string]interface{} `json:"incident_history"`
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

// normalizeStatusPercentages adjusts status breakdown percentages to sum strictly to 100.0%
func normalizeStatusPercentages(stats []ViolationStatusStat, total int) []ViolationStatusStat {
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

// withSiteTx executes a transaction with app.site_id RLS context set
func (s *Server) withSiteTx(ctx context.Context, siteID string, fn func(tx *sql.Tx) error) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if siteID != "" && siteID != "ALL" {
		if _, err := tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", siteID); err != nil {
			return err
		}
	}

	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}

// violationLookupSites returns only the sites the caller may access, so a violation id
// is never looked up (or its existence revealed) in a site the caller is not allowed to see.
// Admins get every active site; other operators get the intersection of their claims
// with the active sites. A violation in another site is reported as not found.
func (s *Server) violationLookupSites(r *http.Request) []string {
	active := s.getActiveSiteIDs(r.Context())
	var out []string
	for _, sid := range active {
		if s.AuthorizeSiteAccess(r, sid) == nil {
			out = append(out, sid)
		}
	}
	return out
}

// getActiveSiteIDs returns the list of active site IDs in the system
func (s *Server) getActiveSiteIDs(ctx context.Context) []string {
	if s.db == nil {
		return []string{}
	}
	var sites []string
	rows, err := s.db.QueryContext(ctx, "SELECT id FROM sites WHERE is_active = true ORDER BY name")
	if err == nil {
		defer rows.Close()
		for rows.Next() {
			var sid string
			if err := rows.Scan(&sid); err == nil {
				sites = append(sites, sid)
			}
		}
	}
	return sites
}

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
	if s.db != nil && len(targetSites) > 0 {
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
	if s.db == nil {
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
		queryErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			// Query violations for this site
			vQuery := `SELECT id, person_id, camera_id, site_id, type, snapshot_path, status, notes,
				created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at
				FROM violations WHERE site_id = $1 ORDER BY created_at DESC`
			vRows, err := tx.QueryContext(ctx, vQuery, sid)
			if err != nil {
				return err
			}
			defer vRows.Close()

			for vRows.Next() {
				var v Violation
				var pID, ackBy, resBy sql.NullString
				var ackAt, resAt sql.NullTime
				var cAt, uAt time.Time

				if err := vRows.Scan(
					&v.ID, &pID, &v.CameraID, &v.SiteID, &v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
					&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt,
				); err != nil {
					continue
				}

				if pID.Valid {
					v.PersonID = &pID.String
				}
				if ackBy.Valid {
					v.AcknowledgedBy = &ackBy.String
				}
				if ackAt.Valid {
					tStr := ackAt.Time.UTC().Format(time.RFC3339)
					v.AcknowledgedAt = &tStr
				}
				if resBy.Valid {
					v.ResolvedBy = &resBy.String
				}
				if resAt.Valid {
					tStr := resAt.Time.UTC().Format(time.RFC3339)
					v.ResolvedAt = &tStr
				}
				cAt = cAt.UTC()
				uAt = uAt.UTC()
				v.CreatedAt = cAt.Format(time.RFC3339)
				v.UpdatedAt = uAt.Format(time.RFC3339)

				totalViolationsAllTime++
				if !cAt.Before(siteTodayStart) {
					totalToday++
					hourlyMap[cAt.In(siteLoc).Hour()]++
				}
				if cAt.After(sevenDaysAgo) {
					totalWeek++
				}
				if cAt.After(thirtyDaysAgo) {
					totalMonth++
					dtStr := cAt.In(siteLoc).Format("2006-01-02")
					dailyMap[dtStr]++
				}

				if hasCustomRange && !cAt.Before(customStart) && !cAt.After(customEnd) {
					var lbl string
					if customEnd.Sub(customStart) <= 48*time.Hour {
						lbl = cAt.Format("2006-01-02 15:00")
					} else {
						lbl = cAt.Format("2006-01-02")
					}
					customMap[lbl]++
				}

				statusCounts[v.Status]++
				typeCounts[v.Type]++
				camCountMap[v.CameraID]++
				siteCountMap[v.SiteID]++

				// Track repeat offenders
				pidKey := "unidentified"
				if v.PersonID != nil && *v.PersonID != "" {
					pidKey = *v.PersonID
				}
				if _, ok := offenderMap[pidKey]; !ok {
					offenderMap[pidKey] = &offenderAgg{name: pidKey}
				}
				offenderMap[pidKey].total++
				if cAt.After(sevenDaysAgo) {
					offenderMap[pidKey].seven7d++
				}

				recentList = append(recentList, v)
			}
			return nil
		})
		if queryErr != nil {
			s.writeError(w, 500, "QUERY_FAILED", "failed to read persisted analytics data", nil)
			return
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
		queryErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			cQuery := `SELECT c.camera_id, c.name,
				(SELECT ch.online FROM camera_health ch WHERE ch.site_id = c.site_id AND ch.camera_id = c.camera_id AND ch.last_heartbeat_at > NOW() - INTERVAL '60 seconds' LIMIT 1) as is_online
				FROM cameras c WHERE c.site_id = $1 ORDER BY c.camera_id`
			cRows, err := tx.QueryContext(ctx, cQuery, sid)
			if err != nil {
				return err
			}
			defer cRows.Close()

			for cRows.Next() {
				var cid, cname string
				var isOnline sql.NullBool
				if err := cRows.Scan(&cid, &cname, &isOnline); err == nil {
					var uptime *float64
					if isOnline.Valid {
						totalSystemCams++
						value := 0.0
						if isOnline.Bool {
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

					cStat := CameraViolationStat{
						CameraID:         cid,
						CameraName:       cname,
						Count:            cnt,
						HitRate:          hitRate,
						UptimePercentage: uptime,
					}
					resp.ByCamera = append(resp.ByCamera, cStat)
					resp.MostActiveCameras = append(resp.MostActiveCameras, cStat)
				}
			}
			return nil
		})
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
		var nameVal string
		if err := s.db.QueryRowContext(ctx, "SELECT name FROM sites WHERE id = $1", sid).Scan(&nameVal); err == nil {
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
				var fullName string
				lookupErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
					return tx.QueryRowContext(ctx, "SELECT full_name FROM employees WHERE site_id = $1 AND employee_id = $2", sid, pid).Scan(&fullName)
				})
				if lookupErr == nil && fullName != "" {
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

func mustJSON(value interface{}) []byte { data, _ := json.Marshal(value); return data }

// siteLocation returns the site's configured timezone, or UTC when the site
// has none or the stored name is not a valid IANA zone.
func (s *Server) siteLocation(ctx context.Context, siteID string) *time.Location {
	var tz sql.NullString
	if err := s.db.QueryRowContext(ctx, `SELECT timezone FROM sites WHERE id = $1`, siteID).Scan(&tz); err != nil || !tz.Valid || tz.String == "" {
		return time.UTC
	}
	loc, err := time.LoadLocation(tz.String)
	if err != nil {
		return time.UTC
	}
	return loc
}

// validDateParam accepts an empty value (no filter) or a real calendar day as YYYY-MM-DD.
func validDateParam(v string) bool {
	if v == "" {
		return true
	}
	_, err := time.Parse("2006-01-02", v)
	return err == nil
}
