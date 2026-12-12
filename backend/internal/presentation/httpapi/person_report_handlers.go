package httpapi

import (
	"fmt"
	"net/http"
	"sort"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/xuri/excelize/v2"
)

// handleSitePersonReports routes /api/v1/sites/{site}/person-reports...:
// the monthly per-person report and its Excel export. Both read the same
// aggregation, so the spreadsheet can never disagree with the screen.
func (s *Server) handleSitePersonReports(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.personRegistry == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	rest := parts[5:]
	switch {
	case len(rest) == 1 && rest[0] == "monthly":
		if r.Method != http.MethodGet {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
			return
		}
		s.handleMonthlyPersonReport(w, r, siteID, false, claims)
	case len(rest) == 2 && rest[0] == "monthly" && rest[1] == "export":
		if r.Method != http.MethodGet {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
			return
		}
		s.handleMonthlyPersonReport(w, r, siteID, true, claims)
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown person report resource", nil)
	}
}

// parseMonthParam reads the required ?month=YYYY-MM parameter and
// returns its UTC window [from, to).
func (s *Server) parseMonthParam(w http.ResponseWriter, r *http.Request) (string, time.Time, time.Time, bool) {
	raw := r.URL.Query().Get("month")
	from, err := time.Parse("2006-01", raw)
	if err != nil || from.Format("2006-01") != raw {
		s.writeError(w, http.StatusBadRequest, "INVALID_MONTH", "A month in YYYY-MM form is required.", nil)
		return "", time.Time{}, time.Time{}, false
	}
	return raw, from, from.AddDate(0, 1, 0), true
}

func (s *Server) handleMonthlyPersonReport(w http.ResponseWriter, r *http.Request, siteID string, export bool, claims *UserClaims) {
	month, from, to, ok := s.parseMonthParam(w, r)
	if !ok {
		return
	}
	rep, err := s.personRegistry.MonthlyPersonReport(r.Context(), siteID, from, to)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not build the monthly report.", err)
		return
	}
	rep.Month = month
	if export {
		s.writeMonthlyReportXLSX(w, r, siteID, rep, claims)
		return
	}
	s.writeJSON(w, http.StatusOK, monthlyReportJSON(rep))
}

func monthlyReportJSON(rep ports.MonthlyPersonReport) map[string]interface{} {
	persons := make([]interface{}, 0, len(rep.Persons))
	for _, p := range rep.Persons {
		var photoID interface{}
		if p.PhotoID != "" {
			photoID = p.PhotoID
		}
		persons = append(persons, map[string]interface{}{
			"person_id":   p.PersonID,
			"business_id": p.BusinessID,
			"full_name":   p.FullName,
			"role_name":   p.RoleName,
			"photo_id":    photoID,
			"total":       p.Total,
			"by_type":     p.ByType,
			"by_rule":     p.ByRule,
			"first_at":    timeOrNil(p.FirstAt),
			"last_at":     timeOrNil(p.LastAt),
			"dwell": map[string]interface{}{
				"visits":         p.DwellVisits,
				"total_sec":      p.DwellTotalSec,
				"over_threshold": p.DwellOverThreshold,
				"over_limit":     p.DwellOverLimit,
				"longest_sec":    p.DwellLongestSec,
			},
		})
	}
	unknownDwell := make([]interface{}, 0, len(rep.UnknownDwell))
	for _, c := range rep.UnknownDwell {
		unknownDwell = append(unknownDwell, map[string]interface{}{
			"cluster_ref":    c.ClusterRef,
			"visits":         c.Visits,
			"total_sec":      c.TotalSec,
			"over_threshold": c.OverThreshold,
			"longest_sec":    c.LongestSec,
		})
	}
	return map[string]interface{}{
		"site_id": rep.SiteID,
		"month":   rep.Month,
		"from":    rep.From.UTC().Format(time.RFC3339),
		"to":      rep.To.UTC().Format(time.RFC3339),
		"persons": persons,
		"unknown": map[string]interface{}{
			"total":   rep.UnknownTotal,
			"by_type": rep.UnknownByType,
		},
		"unknown_dwell": unknownDwell,
		"by_role":       rep.ByRole,
		"by_rule":       rep.ByRule,
		"unknown_alerts": map[string]interface{}{
			"total":         rep.UnknownAlerts.Total,
			"by_severity":   rep.UnknownAlerts.BySeverity,
			"by_cause":      rep.UnknownAlerts.ByCause,
			"by_resolution": rep.UnknownAlerts.ByResolution,
		},
	}
}

// writeMonthlyReportXLSX renders the monthly report as a workbook with
// the platform's export conventions (excelize, the reports export's
// header style, spreadsheetSafe on every operator-typed string): a
// Summary sheet (one row per person, repeat offenders first, the unknown
// remainder as its own row), a Violations by type sheet (one row per
// person and type), and a Dwell sheet (persons and unknown clusters).
// The export is audited.
func (s *Server) writeMonthlyReportXLSX(w http.ResponseWriter, r *http.Request, siteID string, rep ports.MonthlyPersonReport, claims *UserClaims) {
	f := excelize.NewFile()
	defer f.Close()

	headerStyle, _ := f.NewStyle(&excelize.Style{
		Font:      &excelize.Font{Bold: true, Color: "#FFFFFF"},
		Fill:      excelize.Fill{Type: "pattern", Color: []string{"#161B26"}, Pattern: 1},
		Alignment: &excelize.Alignment{Horizontal: "center", Vertical: "center"},
	})
	writeSheet := func(name string, headers []string, rows [][]interface{}) {
		if name == "Summary" {
			_ = f.SetSheetName("Sheet1", name)
		} else {
			_, _ = f.NewSheet(name)
		}
		for colIdx, h := range headers {
			cell, _ := excelize.CoordinatesToCellName(colIdx+1, 1)
			_ = f.SetCellValue(name, cell, h)
		}
		_ = f.SetRowStyle(name, 1, 1, headerStyle)
		_ = f.SetRowHeight(name, 1, 26)
		for rowIdx, row := range rows {
			for colIdx, val := range row {
				cell, _ := excelize.CoordinatesToCellName(colIdx+1, rowIdx+2)
				if str, ok := val.(string); ok {
					val = spreadsheetSafe(str)
				}
				_ = f.SetCellValue(name, cell, val)
			}
		}
	}

	summaryRows := [][]interface{}{}
	for _, p := range rep.Persons {
		summaryRows = append(summaryRows, []interface{}{
			p.BusinessID, p.FullName, p.Total, timeOrEmpty(p.FirstAt), timeOrEmpty(p.LastAt),
			p.DwellVisits, p.DwellTotalSec, p.DwellOverThreshold, p.DwellLongestSec, p.RoleName,
		})
	}
	summaryRows = append(summaryRows, []interface{}{
		"", "Unknown (not enrolled)", rep.UnknownTotal, "", "", 0, 0, 0, 0, "",
	})
	writeSheet("Summary", []string{"Business ID", "Full name", "Total violations", "First violation", "Last violation",
		"Dwell visits", "Dwell total (sec)", "Dwell over threshold", "Dwell longest (sec)", "Role"}, summaryRows)

	typeRows := [][]interface{}{}
	for _, p := range rep.Persons {
		for _, vtype := range sortedKeys(p.ByType) {
			typeRows = append(typeRows, []interface{}{p.BusinessID, p.FullName, vtype, p.ByType[vtype]})
		}
	}
	for _, vtype := range sortedKeys(rep.UnknownByType) {
		typeRows = append(typeRows, []interface{}{"", "Unknown (not enrolled)", vtype, rep.UnknownByType[vtype]})
	}
	writeSheet("Violations by type", []string{"Business ID", "Full name", "Violation type", "Count"}, typeRows)

	dwellRows := [][]interface{}{}
	for _, p := range rep.Persons {
		if p.DwellVisits == 0 {
			continue
		}
		dwellRows = append(dwellRows, []interface{}{
			p.FullName + " (" + p.BusinessID + ")", "", p.DwellVisits, p.DwellTotalSec, p.DwellOverThreshold, p.DwellLongestSec,
		})
	}
	for _, c := range rep.UnknownDwell {
		dwellRows = append(dwellRows, []interface{}{
			"Unknown (not enrolled)", c.ClusterRef, c.Visits, c.TotalSec, c.OverThreshold, c.LongestSec,
		})
	}
	writeSheet("Dwell", []string{"Person", "Cluster ref", "Visits", "Total (sec)", "Over threshold", "Longest (sec)"}, dwellRows)

	roleRows := [][]interface{}{}
	for _, role := range sortedKeys(rep.ByRole) {
		roleRows = append(roleRows, []interface{}{role, rep.ByRole[role]})
	}
	writeSheet("Violations by role", []string{"Role (at decision time)", "Count"}, roleRows)

	ruleRows := [][]interface{}{}
	for _, rule := range sortedKeys(rep.ByRule) {
		ruleRows = append(ruleRows, []interface{}{rule, rep.ByRule[rule]})
	}
	writeSheet("Violations by rule", []string{"Rule code", "Count"}, ruleRows)

	alertRows := [][]interface{}{{"Total", rep.UnknownAlerts.Total}}
	for _, severity := range sortedKeys(rep.UnknownAlerts.BySeverity) {
		alertRows = append(alertRows, []interface{}{"Severity: " + severity, rep.UnknownAlerts.BySeverity[severity]})
	}
	for _, cause := range sortedKeys(rep.UnknownAlerts.ByCause) {
		alertRows = append(alertRows, []interface{}{"Cause: " + cause, rep.UnknownAlerts.ByCause[cause]})
	}
	for _, resolution := range sortedKeys(rep.UnknownAlerts.ByResolution) {
		alertRows = append(alertRows, []interface{}{"Resolution: " + resolution, rep.UnknownAlerts.ByResolution[resolution]})
	}
	writeSheet("Unknown alerts", []string{"Measure", "Count"}, alertRows)

	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_REPORT_EXPORTED", "person_report", map[string]interface{}{
		"month": rep.Month, "persons": len(rep.Persons), "unknown_total": rep.UnknownTotal, "operator": claims.FullName,
	})
	w.Header().Set("Content-Type", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
	w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=\"person-report-%s.xlsx\"", rep.Month))
	if err := f.Write(w); err != nil {
		s.fail(w, http.StatusInternalServerError, "The export could not be generated.", err)
	}
}

func timeOrEmpty(t *time.Time) string {
	if t == nil {
		return ""
	}
	return t.UTC().Format(time.RFC3339)
}

func sortedKeys(m map[string]int) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}
