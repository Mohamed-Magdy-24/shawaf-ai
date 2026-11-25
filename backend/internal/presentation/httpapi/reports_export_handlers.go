package httpapi

import (
	"database/sql"
	"encoding/csv"
	"fmt"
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
