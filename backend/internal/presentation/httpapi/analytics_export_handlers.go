package httpapi

import (
	"context"
	"database/sql"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/xuri/excelize/v2"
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

// handleViolations handles GET /api/v1/violations and POST /api/v1/violations
func (s *Server) handleViolations(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		s.handleListViolations(w, r)
	case http.MethodPost:
		s.handleCreateViolation(w, r)
	default:
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
	}
}

// handleListViolations returns filtered violations
func (s *Server) handleListViolations(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	targetSites, err := s.resolveRequestedSites(r, siteID)
	if err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	if s.db == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data":  []Violation{},
			"total": 0,
		})
		return
	}

	ctx := r.Context()

	statusFilter := r.URL.Query().Get("status")
	typeFilter := r.URL.Query().Get("type")
	personFilter := r.URL.Query().Get("person_id")
	cameraFilter := r.URL.Query().Get("camera_id")

	// date=YYYY-MM-DD limits the list to one calendar day in the site's own timezone.
	dateFilter := r.URL.Query().Get("date")
	if !validDateParam(dateFilter) {
		s.writeError(w, http.StatusBadRequest, "INVALID_DATE", "Use a date like 2026-11-25.", nil)
		return
	}

	results := []Violation{}

	for _, sid := range targetSites {
		queryErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			query := `SELECT v.id, v.person_id, v.camera_id, COALESCE(c.name, v.camera_id) as cam_name,
				v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
				v.type, v.snapshot_path, v.status, v.notes, v.created_at, v.updated_at,
				v.acknowledged_by, v.acknowledged_at, v.resolved_by, v.resolved_at, v.incident_id::text
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				WHERE v.site_id = $1`

			var args []interface{}
			args = append(args, sid)
			argIdx := 2

			if statusFilter != "" && statusFilter != "ALL" {
				query += fmt.Sprintf(" AND UPPER(v.status) = UPPER($%d)", argIdx)
				args = append(args, statusFilter)
				argIdx++
			}
			if typeFilter != "" && typeFilter != "ALL" {
				query += fmt.Sprintf(" AND v.type = $%d", argIdx)
				args = append(args, typeFilter)
				argIdx++
			}
			if cameraFilter != "" {
				query += fmt.Sprintf(" AND v.camera_id = $%d", argIdx)
				args = append(args, cameraFilter)
				argIdx++
			}
			if personFilter != "" {
				if personFilter == "unidentified" {
					query += " AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')"
				} else {
					query += fmt.Sprintf(" AND v.person_id = $%d", argIdx)
					args = append(args, personFilter)
					argIdx++
				}
			}

			if dateFilter != "" {
				loc := s.siteLocation(ctx, sid)
				day, _ := time.ParseInLocation("2006-01-02", dateFilter, loc)
				query += fmt.Sprintf(" AND v.created_at >= $%d AND v.created_at < $%d", argIdx, argIdx+1)
				args = append(args, day, day.AddDate(0, 0, 1))
				argIdx += 2
			}

			query += " ORDER BY v.created_at DESC LIMIT 500"

			rows, err := tx.QueryContext(ctx, query, args...)
			if err != nil {
				return err
			}
			defer rows.Close()

			for rows.Next() {
				var v Violation
				var pID, ackBy, resBy, incID sql.NullString
				var ackAt, resAt sql.NullTime
				var cAt, uAt time.Time

				if err := rows.Scan(
					&v.ID, &pID, &v.CameraID, &v.CameraName, &v.SiteID, &v.SiteName,
					&v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
					&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt, &incID,
				); err != nil {
					continue
				}

				if incID.Valid {
					v.IncidentID = &incID.String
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
				v.CreatedAt = cAt.UTC().Format(time.RFC3339)
				v.UpdatedAt = uAt.UTC().Format(time.RFC3339)

				results = append(results, v)
			}
			return nil
		})
		if queryErr != nil {
			s.writeError(w, 500, "QUERY_FAILED", "failed to read persisted analytics data", nil)
			return
		}
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data":  results,
		"total": len(results),
	})
}

// handleCreateViolation handles POST /api/v1/violations
func (s *Server) handleCreateViolation(w http.ResponseWriter, r *http.Request) {
	if s.db == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database connection unavailable", nil)
		return
	}

	var req struct {
		SiteID       string  `json:"site_id"`
		CameraID     string  `json:"camera_id"`
		PersonID     *string `json:"person_id"`
		Type         string  `json:"type"`
		SnapshotPath string  `json:"snapshot_path"`
		Status       string  `json:"status"`
		Notes        string  `json:"notes"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", err.Error(), nil)
		return
	}

	if req.SiteID == "" || req.CameraID == "" || req.Type == "" {
		s.writeError(w, http.StatusBadRequest, "MISSING_REQUIRED_FIELDS", "site_id, camera_id, and type are required", nil)
		return
	}

	if err := s.AuthorizeSiteAccess(r, req.SiteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	// Violations are produced by the detection pipeline. A hand-made record is an admin-only
	// tool and always starts as NEW: an operator must not be able to file an already "RESOLVED"
	// incident or invent one for a camera that does not exist.
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only an administrator can record a violation by hand.", nil)
		return
	}
	status := strings.ToUpper(strings.TrimSpace(req.Status))
	if status == "" {
		status = "NEW"
	}
	if status != "NEW" {
		s.writeError(w, http.StatusBadRequest, "INVALID_STATUS", "A new violation always starts as NEW.", nil)
		return
	}
	if len(req.CameraID) > 100 || len(req.Type) > 100 || len(req.SnapshotPath) > 255 || len(req.Notes) > maxNoteLen ||
		(req.PersonID != nil && len(*req.PersonID) > 100) {
		s.writeError(w, http.StatusBadRequest, "FIELD_TOO_LONG", "One of the fields is longer than allowed.", nil)
		return
	}
	if sp := req.SnapshotPath; sp != "" && (strings.Contains(sp, "..") || strings.HasPrefix(sp, "/") || strings.Contains(sp, "\\")) {
		s.writeError(w, http.StatusBadRequest, "INVALID_SNAPSHOT_PATH", "The snapshot path must be relative to the site's evidence folder.", nil)
		return
	}

	newID := uuid.New().String()
	now := time.Now().UTC()

	ctx := r.Context()
	err := s.withSiteTx(ctx, req.SiteID, func(tx *sql.Tx) error {
		var cameraExists bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM cameras WHERE site_id = $1 AND camera_id = $2)`, req.SiteID, req.CameraID).Scan(&cameraExists); err != nil {
			return err
		}
		if !cameraExists {
			return errUnknownCamera
		}
		insertQuery := `INSERT INTO violations 
			(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`
		_, err := tx.ExecContext(ctx, insertQuery, newID, req.PersonID, req.CameraID, req.SiteID, req.Type, req.SnapshotPath, status, req.Notes, now, now)
		return err
	})

	if errors.Is(err, errUnknownCamera) {
		s.writeError(w, http.StatusBadRequest, "UNKNOWN_CAMERA", "That camera is not registered for this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The record could not be saved.", err)
		return
	}

	createdAtStr := now.Format(time.RFC3339)
	resp := Violation{
		ID:           newID,
		PersonID:     req.PersonID,
		CameraID:     req.CameraID,
		SiteID:       req.SiteID,
		Type:         req.Type,
		SnapshotPath: req.SnapshotPath,
		Status:       status,
		Notes:        req.Notes,
		CreatedAt:    createdAtStr,
		UpdatedAt:    createdAtStr,
	}

	s.writeJSON(w, http.StatusCreated, resp)
}

// handleViolationItemSubRoutes routes /api/v1/violations/{id}/...
func (s *Server) handleViolationItemSubRoutes(w http.ResponseWriter, r *http.Request) {
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	// e.g. ["api", "v1", "violations", "{id}", "acknowledge"]
	if len(parts) < 4 {
		s.writeError(w, http.StatusBadRequest, "INVALID_PATH", "violation id required", nil)
		return
	}
	violationID := parts[3]
	action := ""
	if len(parts) >= 5 {
		action = parts[4]
	}

	if action == "snapshot" {
		s.handleViolationSnapshot(w, r, violationID)
		return
	}
	if action == "clip" {
		s.handleViolationClip(w, r, violationID)
		return
	}
	switch action {
	case "acknowledge":
		s.transitionViolation(w, r, violationID, "ACKNOWLEDGED")
	case "resolve":
		s.transitionViolation(w, r, violationID, "RESOLVED")
	case "dismiss", "false_positive":
		s.transitionViolation(w, r, violationID, "FALSE_POSITIVE")
	case "action":
		var body struct {
			Action string `json:"action"`
			Notes  string `json:"notes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			s.writeError(w, 400, "INVALID_JSON", "invalid action payload", nil)
			return
		}
		targetStatus := "ACKNOWLEDGED"
		if !strings.EqualFold(body.Action, "ACKNOWLEDGE") && !strings.EqualFold(body.Action, "ESCALATE") && !strings.EqualFold(body.Action, "RESOLVE") && !strings.EqualFold(body.Action, "FALSE_POSITIVE") && !strings.EqualFold(body.Action, "DISMISS") {
			s.writeError(w, 400, "INVALID_ACTION", "unsupported action", nil)
			return
		}
		if strings.EqualFold(body.Action, "RESOLVE") {
			targetStatus = "RESOLVED"
		} else if strings.EqualFold(body.Action, "FALSE_POSITIVE") || strings.EqualFold(body.Action, "DISMISS") {
			targetStatus = "FALSE_POSITIVE"
		}
		r.Body = io.NopCloser(strings.NewReader(string(mustJSON(map[string]string{"notes": body.Notes}))))
		s.transitionViolation(w, r, violationID, targetStatus)
	case "":
		if r.Method == http.MethodGet {
			s.handleGetViolation(w, r, violationID)
		} else if r.Method == http.MethodPatch || r.Method == http.MethodPut {
			var body struct {
				Status string `json:"status"`
				Notes  string `json:"notes"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			if body.Status != "" {
				r.Body = io.NopCloser(strings.NewReader(string(mustJSON(map[string]string{"notes": body.Notes}))))
				s.transitionViolation(w, r, violationID, body.Status)
			} else {
				s.handleGetViolation(w, r, violationID)
			}
		} else {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown violation sub-action", nil)
	}
}

// handleSiteViolationAction routes /api/v1/sites/{site_id}/violations/{id}/{action}
func (s *Server) handleSiteViolationAction(w http.ResponseWriter, r *http.Request, siteID, violationID, action string) {
	switch action {
	case "acknowledge":
		s.transitionViolation(w, r, violationID, "ACKNOWLEDGED")
	case "resolve":
		s.transitionViolation(w, r, violationID, "RESOLVED")
	case "dismiss", "false_positive":
		s.transitionViolation(w, r, violationID, "FALSE_POSITIVE")
	case "":
		if r.Method == http.MethodGet {
			s.handleGetViolation(w, r, violationID)
		} else {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown action", nil)
	}
}

// handleGetViolation retrieves a single violation by ID
func (s *Server) handleGetViolation(w http.ResponseWriter, r *http.Request, violationID string) {
	if s.db == nil {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
		return
	}

	ctx := r.Context()
	targetSites := s.violationLookupSites(r)
	for _, sid := range targetSites {
		var v Violation
		var pID, ackBy, resBy sql.NullString
		var ackAt, resAt sql.NullTime
		var cAt, uAt time.Time
		found := false

		_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			query := `SELECT v.id, v.person_id, v.camera_id, COALESCE(c.name, v.camera_id) as cam_name,
				v.site_id, COALESCE(s.name, v.site_id::text) as site_name,
				v.type, v.snapshot_path, v.status, v.notes, v.created_at, v.updated_at,
				v.acknowledged_by, v.acknowledged_at, v.resolved_by, v.resolved_at
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				WHERE v.id = $1`
			err := tx.QueryRowContext(ctx, query, violationID).Scan(
				&v.ID, &pID, &v.CameraID, &v.CameraName, &v.SiteID, &v.SiteName,
				&v.Type, &v.SnapshotPath, &v.Status, &v.Notes,
				&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt,
			)
			if err == nil {
				found = true
			}
			return err
		})

		if found {
			// Check AuthorizeSiteAccess for the target site BEFORE returning data (Part 1 requirement)
			if err := s.AuthorizeSiteAccess(r, sid); err != nil {
				s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
				return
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
			v.CreatedAt = cAt.UTC().Format(time.RFC3339)
			v.UpdatedAt = uAt.UTC().Format(time.RFC3339)

			s.writeJSON(w, http.StatusOK, v)
			return
		}
	}

	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}

// transitionViolation executes workflow status transitions (NEW -> ACKNOWLEDGED -> RESOLVED)
func (s *Server) transitionViolation(w http.ResponseWriter, r *http.Request, violationID, newStatus string) {
	if r.Method != http.MethodPost && r.Method != http.MethodPatch && r.Method != http.MethodPut {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "mutation requires POST, PATCH or PUT", nil)
		return
	}
	newStatus = strings.ToUpper(newStatus)
	if newStatus != "ACKNOWLEDGED" && newStatus != "RESOLVED" && newStatus != "FALSE_POSITIVE" {
		s.writeError(w, 400, "INVALID_STATUS", "unsupported violation state", nil)
		return
	}
	if s.db == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}

	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}

	// Part 1 Item 2: Derive actor exclusively from immutable authenticated operator ID.
	// The JSON actor field must never override it.
	actor := claims.UserID

	var reqBody struct {
		Notes string `json:"notes"`
		Actor string `json:"actor"`
	}
	_ = json.NewDecoder(r.Body).Decode(&reqBody)
	if newStatus == "FALSE_POSITIVE" && len(strings.TrimSpace(reqBody.Notes)) < 10 {
		s.writeError(w, 400, "REASON_REQUIRED", "dismissal requires an audit note of at least 10 characters", nil)
		return
	}
	// reqBody.Actor is strictly ignored to prevent forgery
	if len(reqBody.Notes) > maxNoteLen {
		s.writeError(w, http.StatusBadRequest, "NOTE_TOO_LONG", "Notes can be at most 1000 characters.", nil)
		return
	}

	ctx := r.Context()
	targetSites := s.violationLookupSites(r)
	now := time.Now().UTC()

	for _, sid := range targetSites {
		var found bool
		var currStatus, currNotes, siteID, camID, vType, snapPath string
		var pID, ackBy, resBy sql.NullString
		var ackAt, resAt sql.NullTime
		var cAt, uAt time.Time

		_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			checkQ := `SELECT id, person_id, camera_id, site_id, type, snapshot_path, status, notes,
				created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at
				FROM violations WHERE id = $1`
			err := tx.QueryRowContext(ctx, checkQ, violationID).Scan(
				&violationID, &pID, &camID, &siteID, &vType, &snapPath, &currStatus, &currNotes,
				&cAt, &uAt, &ackBy, &ackAt, &resBy, &resAt,
			)
			if err == nil {
				found = true
			}
			return err
		})

		if found {
			// Part 1 Item 2: Check AuthorizeSiteAccess for the target site BEFORE any mutation!
			if err := s.AuthorizeSiteAccess(r, sid); err != nil {
				s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
				return
			}

			// Authorized: now execute mutation under tenant RLS transaction
			var updatedViolation *Violation
			mutationErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
				// Lock both records in the same order as event-originated actions.
				// The event link includes occurred_at because events are partitioned.
				var eventID sql.NullString
				var eventAt sql.NullTime
				if err := tx.QueryRowContext(ctx, `SELECT event_id, event_occurred_at FROM violations WHERE id=$1`, violationID).Scan(&eventID, &eventAt); err != nil {
					return err
				}
				targetState := domain.EventState(newStatus)
				if newStatus == "FALSE_POSITIVE" {
					targetState = domain.StateDismissed
				}
				if eventID.Valid && eventAt.Valid {
					var event domain.Event
					if err := tx.QueryRowContext(ctx, `SELECT state FROM events WHERE site_id=$1 AND event_id=$2 AND occurred_at=$3 FOR UPDATE`, sid, eventID.String, eventAt.Time).Scan(&event.State); err != nil {
						return err
					}
					if err := event.TransitionTo(targetState, reqBody.Notes); err != nil {
						return err
					}
				}
				if err := tx.QueryRowContext(ctx, `SELECT status, notes FROM violations WHERE id=$1 FOR UPDATE`, violationID).Scan(&currStatus, &currNotes); err != nil {
					return err
				}
				currentState := domain.EventState(currStatus)
				if currStatus == "FALSE_POSITIVE" {
					currentState = domain.StateDismissed
				}
				current := domain.Event{State: currentState}
				if err := current.TransitionTo(targetState, reqBody.Notes); err != nil {
					return err
				}
				notes := currNotes
				if reqBody.Notes != "" {
					if notes != "" {
						notes += " | " + reqBody.Notes
					} else {
						notes = reqBody.Notes
					}
				}

				if newStatus == "ACKNOWLEDGED" {
					updateQ := `UPDATE violations SET status = 'ACKNOWLEDGED', acknowledged_by = $1, acknowledged_at = $2, notes = $3, updated_at = $4 WHERE id = $5`
					if _, err := tx.ExecContext(ctx, updateQ, actor, now, notes, now, violationID); err != nil {
						return err
					}
					ackBy = sql.NullString{String: actor, Valid: true}
					ackAt = sql.NullTime{Time: now, Valid: true}
				} else if newStatus == "RESOLVED" {
					updateQ := `UPDATE violations SET status = 'RESOLVED', resolved_by = $1, resolved_at = $2, notes = $3, updated_at = $4 WHERE id = $5`
					if _, err := tx.ExecContext(ctx, updateQ, actor, now, notes, now, violationID); err != nil {
						return err
					}
					resBy = sql.NullString{String: actor, Valid: true}
					resAt = sql.NullTime{Time: now, Valid: true}
				} else {
					updateQ := `UPDATE violations SET status = $1, notes = $2, updated_at = $3 WHERE id = $4`
					if _, err := tx.ExecContext(ctx, updateQ, newStatus, notes, now, violationID); err != nil {
						return err
					}
				}

				v := &Violation{
					ID:           violationID,
					CameraID:     camID,
					SiteID:       siteID,
					Type:         vType,
					SnapshotPath: snapPath,
					Status:       newStatus,
					Notes:        notes,
					CreatedAt:    cAt.UTC().Format(time.RFC3339),
					UpdatedAt:    now.Format(time.RFC3339),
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
				if eventID.Valid && eventAt.Valid {
					if _, err := tx.ExecContext(ctx, `UPDATE events SET state=$1, dismissed_reason=$2 WHERE site_id=$3 AND event_id=$4 AND occurred_at=$5`, string(targetState), reqBody.Notes, sid, eventID.String, eventAt.Time); err != nil {
						return err
					}
					if _, err := tx.ExecContext(ctx, `INSERT INTO incident_actions (event_id,site_id,user_id,action_type,note) VALUES ($1,$2,$3,$4,$5)`, eventID.String, sid, actor, string(targetState), reqBody.Notes); err != nil {
						return err
					}
				}
				updatedViolation = v
				return nil
			})

			if mutationErr != nil || updatedViolation == nil {
				status := http.StatusInternalServerError
				if errors.Is(mutationErr, domain.ErrInvalidState) {
					status = http.StatusConflict
				}
				s.writeError(w, status, "UPDATE_FAILED", "failed to update violation", nil)
				return
			}

			InvalidateAlertCache(sid)
			s.writeJSON(w, http.StatusOK, updatedViolation)
			return
		}
	}

	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}

// handleReportsExport streams filtered violations to CSV or Excel (.xlsx)
func (s *Server) handleReportsExport(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	format := strings.ToLower(r.URL.Query().Get("format"))
	if format == "" {
		format = "csv"
	}

	targetSites, err := s.resolveRequestedSites(r, siteID)
	if err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	// Extract filters
	startDate := r.URL.Query().Get("start_date")
	endDate := r.URL.Query().Get("end_date")
	cameraID := r.URL.Query().Get("camera_id")
	vType := r.URL.Query().Get("type")
	if vType == "" {
		vType = r.URL.Query().Get("event_type")
	}
	status := r.URL.Query().Get("status")
	personID := r.URL.Query().Get("person_id")

	if (startDate != "" && !validExportTimes(startDate)) || (endDate != "" && !validExportTimes(endDate)) {
		s.writeError(w, http.StatusBadRequest, "INVALID_RANGE", "start_date and end_date must be valid dates (YYYY-MM-DD or RFC 3339).", nil)
		return
	}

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
		ctx := r.Context()

		for _, sid := range targetSites {
			exportErr := s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
				query := `SELECT 
					v.id, 
					COALESCE(v.person_id, 'unidentified') as pid,
					v.created_at,
					v.camera_id,
					COALESCE(c.name, v.camera_id) as cam_name,
					v.site_id,
					COALESCE(s.name, v.site_id::text) as site_name,
					v.type,
					v.snapshot_path,
					v.status,
					COALESCE(v.resolved_by, v.acknowledged_by, '') as updated_by,
					v.notes
				FROM violations v
				LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
				LEFT JOIN sites s ON v.site_id = s.id
				WHERE v.site_id = $1`

				var args []interface{}
				args = append(args, sid)
				argIdx := 2

				if startDate != "" {
					query += fmt.Sprintf(" AND v.created_at >= $%d", argIdx)
					args = append(args, startDate)
					argIdx++
				}
				if endDate != "" {
					query += fmt.Sprintf(" AND v.created_at <= $%d", argIdx)
					args = append(args, endDate)
					argIdx++
				}
				if cameraID != "" {
					query += fmt.Sprintf(" AND v.camera_id = $%d", argIdx)
					args = append(args, cameraID)
					argIdx++
				}
				if vType != "" && vType != "ALL" {
					query += fmt.Sprintf(" AND v.type = $%d", argIdx)
					args = append(args, vType)
					argIdx++
				}
				if status != "" && status != "ALL" {
					query += fmt.Sprintf(" AND UPPER(v.status) = UPPER($%d)", argIdx)
					args = append(args, status)
					argIdx++
				}
				if personID != "" {
					if personID == "unidentified" {
						query += " AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')"
					} else {
						query += fmt.Sprintf(" AND v.person_id = $%d", argIdx)
						args = append(args, personID)
						argIdx++
					}
				}

				query += " ORDER BY v.created_at DESC LIMIT 5000"

				dbRows, err := tx.QueryContext(ctx, query, args...)
				if err != nil {
					return err
				}
				defer dbRows.Close()

				for dbRows.Next() {
					var rRow ExportRow
					var t time.Time
					var snap string
					if err := dbRows.Scan(&rRow.EventID, &rRow.PersonID, &t, &rRow.CameraID, &rRow.CameraName,
						&rRow.SiteID, &rRow.SiteName, &rRow.EventType, &snap, &rRow.Status, &rRow.UpdatedBy, &rRow.Notes); err == nil {
						rRow.Timestamp = t.UTC().Format(time.RFC3339)
						rRow.SnapshotURL = snap
						if snap != "" && !strings.HasPrefix(snap, "http") && !strings.HasPrefix(snap, "/") {
							rRow.SnapshotURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", rRow.SiteID, snap)
						}
						rowsData = append(rowsData, rRow)
					}
				}
				return dbRows.Err()
			})
			if exportErr != nil {
				// A partial export that looks complete is worse than an error.
				s.fail(w, http.StatusInternalServerError, "The export could not be generated.", exportErr)
				return
			}
		}
	}

	// Sort exported rows globally across all sites by timestamp descending
	sort.Slice(rowsData, func(i, j int) bool {
		return rowsData[i].Timestamp > rowsData[j].Timestamp
	})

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
				strings.ToLower(row.Status),
				row.UpdatedBy,
				row.Notes,
			}
			for colIdx, val := range vals {
				cell, _ := excelize.CoordinatesToCellName(colIdx+1, rowNum)
				if str, ok := val.(string); ok {
					val = spreadsheetSafe(str)
				}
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
			_ = f.SetCellValue(summarySheet, fmt.Sprintf("A%d", tRow), spreadsheetSafe(tName))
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
		_ = writer.Write(spreadsheetSafeRow([]string{
			row.PersonID,
			row.Timestamp,
			row.CameraID,
			row.CameraName,
			row.SiteID,
			row.SiteName,
			row.EventType,
			row.SnapshotURL,
			strings.ToLower(row.Status),
			row.UpdatedBy,
			row.Notes,
		}))
	}
	writer.Flush()
}

// handlePersonProfile returns aggregated person violation record & timeline
func (s *Server) handlePersonProfile(w http.ResponseWriter, r *http.Request) {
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

	siteID := r.URL.Query().Get("site_id")
	targetSites, err := s.resolveRequestedSites(r, siteID)
	if err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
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
		// Query employee details strictly within authorized targetSites under RLS context
		for _, sid := range targetSites {
			_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
				var fullName, dept, photoPath sql.NullString
				err := tx.QueryRowContext(ctx, "SELECT full_name, department, photo_rel_path FROM employees WHERE employee_id = $1 AND site_id = $2 LIMIT 1", personID, sid).Scan(&fullName, &dept, &photoPath)
				if err == nil {
					if fullName.Valid && fullName.String != "" {
						resp.FullName = fullName.String
					}
					if dept.Valid && dept.String != "" {
						resp.Department = dept.String
					}
					if photoPath.Valid && photoPath.String != "" {
						resp.PhotoURL = photoPath.String
					}
				}
				return err
			})
			if resp.FullName != personID {
				break
			}
		}
	}

	sitesMap := make(map[string]bool)
	camsMap := make(map[string]bool)
	typeMap := make(map[string]int)
	sevenDaysAgo := time.Now().UTC().AddDate(0, 0, -repeatOffenderWindowDays)

	for _, sid := range targetSites {
		_ = s.withSiteTx(ctx, sid, func(tx *sql.Tx) error {
			baseQuery := `SELECT 
				v.id, v.created_at, v.site_id, COALESCE(s.name, v.site_id::text) as sname,
				v.camera_id, COALESCE(c.name, v.camera_id) as cname,
				v.type, v.status, v.snapshot_path,
				COALESCE(v.resolved_by, v.acknowledged_by, '') as updated_by,
				v.notes
			FROM violations v
			LEFT JOIN sites s ON v.site_id = s.id
			LEFT JOIN cameras c ON v.site_id = c.site_id AND v.camera_id = c.camera_id
			WHERE v.site_id = $1`

			var rows *sql.Rows
			var err error

			if personID == "unidentified" {
				q := baseQuery + ` AND (v.person_id IS NULL OR v.person_id = '' OR v.person_id = 'unidentified')
					ORDER BY v.created_at DESC LIMIT 200`
				rows, err = tx.QueryContext(ctx, q, sid)
			} else {
				q := baseQuery + ` AND v.person_id = $2
					ORDER BY v.created_at DESC LIMIT 200`
				rows, err = tx.QueryContext(ctx, q, sid, personID)
			}

			if err != nil {
				return err
			}
			defer rows.Close()

			for rows.Next() {
				var vid, vsid, sname, cid, cname, vtype, st, snap, upBy, notes string
				var cAt time.Time
				if err := rows.Scan(&vid, &cAt, &vsid, &sname, &cid, &cname, &vtype, &st, &snap, &upBy, &notes); err == nil {
					resp.TotalViolations++
					if cAt.After(sevenDaysAgo) {
						resp.Violations7Days++
					}
					sitesMap[sname] = true
					camsMap[cname] = true
					typeMap[vtype]++

					snapURL := snap
					if snap != "" && !strings.HasPrefix(snap, "http") && !strings.HasPrefix(snap, "/") {
						snapURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", vsid, snap)
					}

					resp.IncidentHistory = append(resp.IncidentHistory, map[string]interface{}{
						"event_id":     vid,
						"id":           vid,
						"occurred_at":  cAt.UTC().Format(time.RFC3339),
						"created_at":   cAt.UTC().Format(time.RFC3339),
						"site_id":      vsid,
						"site_name":    sname,
						"camera_id":    cid,
						"camera_name":  cname,
						"type":         vtype,
						"status":       st,
						"snapshot_url": snapURL,
						"updated_by":   upBy,
						"notes":        notes,
					})
				}
			}
			return nil
		})
	}

	resp.IsRepeatOffender = resp.Violations7Days > repeatOffenderThreshold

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
