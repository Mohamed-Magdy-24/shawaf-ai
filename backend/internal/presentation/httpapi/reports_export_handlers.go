package httpapi

import (
	"encoding/csv"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/xuri/excelize/v2"
)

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
		PersonName  string
		Department  string
		ZoneName    string
		Rule        string
	}

	var rowsData []ExportRow

	if s.violations != nil {
		ctx := r.Context()
		f := ports.ViolationExportFilter{StartDate: startDate, EndDate: endDate, CameraID: cameraID, Type: vType, Status: status, PersonID: personID}
		for _, sid := range targetSites {
			recs, exportErr := s.violations.ExportViolations(ctx, sid, f)
			if exportErr != nil {
				// A partial export that looks complete is worse than an error.
				s.fail(w, http.StatusInternalServerError, "The export could not be generated.", exportErr)
				return
			}
			for _, v := range recs {
				row := ExportRow{EventID: v.ID, PersonID: v.PersonID, Timestamp: v.CreatedAt.UTC().Format(time.RFC3339), CameraID: v.CameraID,
					CameraName: v.CameraName, SiteID: v.SiteID, SiteName: v.SiteName, EventType: v.Type, SnapshotURL: v.SnapshotPath,
					Status: v.Status, UpdatedBy: v.UpdatedBy, Notes: v.Notes,
					PersonName: orUnknown(v.PersonName), Department: orUnknown(v.Department), ZoneName: orUnknown(v.ZoneName), Rule: v.RuleText}
				if row.PersonID == "" || row.PersonID == "unidentified" {
					row.PersonID = unknownLabel
				}
				if v.SnapshotPath != "" && !strings.HasPrefix(v.SnapshotPath, "http") && !strings.HasPrefix(v.SnapshotPath, "/") {
					row.SnapshotURL = fmt.Sprintf("/api/v1/sites/%s/snapshots/%s", v.SiteID, v.SnapshotPath)
				}
				rowsData = append(rowsData, row)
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

		headers := []string{"Person Name", "Person ID", "Department", "Zone", "Rule", "Timestamp", "Camera ID", "Camera Name", "Site ID", "Site Name", "Violation Type", "Snapshot URL", "Status", "Updated By", "Notes"}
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
				row.PersonName,
				row.PersonID,
				row.Department,
				row.ZoneName,
				row.Rule,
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

		_ = f.SetColWidth(violationsSheet, "A", "E", 24)
		_ = f.SetColWidth(violationsSheet, "F", "F", 24)
		_ = f.SetColWidth(violationsSheet, "G", "H", 22)
		_ = f.SetColWidth(violationsSheet, "I", "J", 20)
		_ = f.SetColWidth(violationsSheet, "K", "K", 22)
		_ = f.SetColWidth(violationsSheet, "L", "L", 35)
		_ = f.SetColWidth(violationsSheet, "M", "O", 25)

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
		"Person Name", "Person ID", "Department", "Zone", "Rule", "Timestamp", "Camera ID", "Camera Name", "Site ID", "Site Name", "Violation Type", "Snapshot URL", "Status", "Updated By", "Notes",
	})

	for _, row := range rowsData {
		_ = writer.Write(spreadsheetSafeRow([]string{
			row.PersonName,
			row.PersonID,
			row.Department,
			row.ZoneName,
			row.Rule,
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

// unknownLabel is what a file says for a person who is not enrolled or a zone that was never named.
const unknownLabel = "Unknown"

func orUnknown(v string) string {
	if strings.TrimSpace(v) == "" {
		return unknownLabel
	}
	return v
}
