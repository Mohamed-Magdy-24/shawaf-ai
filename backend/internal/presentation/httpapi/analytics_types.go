package httpapi

import (
	"math"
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
	// Where it happened and under which rule, as they were at the time; PersonName and Department are empty for someone who is not enrolled.
	ZoneID     string `json:"zone_id,omitempty"`
	ZoneName   string `json:"zone_name,omitempty"`
	RuleText   string `json:"rule_text,omitempty"`
	PersonName string `json:"person_name,omitempty"`
	Department string `json:"department,omitempty"`
	// Role-rule snapshot (migration 00040); absent on legacy violations.
	RoleName       string  `json:"role_name,omitempty"`
	RuleCode       string  `json:"rule_code,omitempty"`
	IdentityStatus string  `json:"identity_status,omitempty"`
	VisitID        *string `json:"visit_id,omitempty"`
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
