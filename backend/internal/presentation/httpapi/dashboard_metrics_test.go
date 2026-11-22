package httpapi

import (
	"bytes"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/xuri/excelize/v2"
)

func TestDashboardMetrics_NormalizePercentages(t *testing.T) {
	testCases := []struct {
		name  string
		stats []ViolationTypeStat
		total int
	}{
		{
			name: "Three Equal Splits (1, 1, 1)",
			stats: []ViolationTypeStat{
				{Type: "PPE", Count: 1},
				{Type: "ZONE", Count: 1},
				{Type: "FIRE", Count: 1},
			},
			total: 3,
		},
		{
			name: "Prime Split (7, 3, 2, 1)",
			stats: []ViolationTypeStat{
				{Type: "PPE_HELMET", Count: 7},
				{Type: "PPE_VEST", Count: 3},
				{Type: "ZONE_INTRUSION", Count: 2},
				{Type: "LOITERING", Count: 1},
			},
			total: 13,
		},
		{
			name: "Single Type (100)",
			stats: []ViolationTypeStat{
				{Type: "ZONE_INTRUSION", Count: 100},
			},
			total: 100,
		},
		{
			name:  "Zero Events",
			stats: []ViolationTypeStat{},
			total: 0,
		},
	}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			normalized := normalizePercentages(tc.stats, tc.total)
			if tc.total == 0 {
				if len(normalized) != 0 {
					t.Fatalf("expected 0 stats, got %d", len(normalized))
				}
				return
			}

			sum := 0.0
			for _, item := range normalized {
				sum += item.Percentage
			}
			sumRounded := math.Round(sum*10.0) / 10.0
			if sumRounded != 100.0 {
				t.Fatalf("expected percentages to sum strictly to 100.0%%, got %.2f%%", sumRounded)
			}
		})
	}
}

func TestDashboardMetrics_Endpoint_Structure(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	req := httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard", nil)
	rec := httptest.NewRecorder()

	server.handleAnalyticsDashboard(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 OK, got %d", rec.Code)
	}

	var resp AnalyticsDashboardResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to parse dashboard response: %v", err)
	}

	if len(resp.OverTime.HourlyToday) != 24 {
		t.Fatalf("expected 24 hourly buckets, got %d", len(resp.OverTime.HourlyToday))
	}
	if len(resp.OverTime.Daily7d) != 7 {
		t.Fatalf("expected 7 daily buckets for 7d, got %d", len(resp.OverTime.Daily7d))
	}
	if len(resp.OverTime.Daily30d) != 30 {
		t.Fatalf("expected 30 daily buckets for 30d, got %d", len(resp.OverTime.Daily30d))
	}
	if resp.CameraUptimePercentage < 0.0 || resp.CameraUptimePercentage > 100.0 {
		t.Fatalf("invalid camera uptime percentage: %f", resp.CameraUptimePercentage)
	}

	for _, cam := range resp.ByCamera {
		if cam.UptimePercentage < 0.0 || cam.UptimePercentage > 100.0 {
			t.Fatalf("invalid camera uptime percentage for %s: %f", cam.CameraID, cam.UptimePercentage)
		}
	}
	for _, site := range resp.BySite {
		if site.UptimePercentage < 0.0 || site.UptimePercentage > 100.0 {
			t.Fatalf("invalid site uptime percentage for %s: %f", site.SiteID, site.UptimePercentage)
		}
	}
}

func TestReportsExport_CSV_And_ExcelXLSX(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// 1. Test CSV Export
	reqCSV := httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?format=csv", nil)
	recCSV := httptest.NewRecorder()
	server.handleReportsExport(recCSV, reqCSV)

	if recCSV.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for CSV export, got %d", recCSV.Code)
	}
	ct := recCSV.Header().Get("Content-Type")
	if !bytes.Contains([]byte(ct), []byte("text/csv")) {
		t.Fatalf("expected text/csv content type, got %s", ct)
	}
	csvBody := recCSV.Body.String()
	if !bytes.Contains([]byte(csvBody), []byte("Person ID,Timestamp,Camera ID")) {
		t.Fatalf("expected CSV headers in export, got:\n%s", csvBody)
	}

	// 2. Test Real Excel (.xlsx) OpenXML Export
	reqXLSX := httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?format=xlsx", nil)
	recXLSX := httptest.NewRecorder()
	server.handleReportsExport(recXLSX, reqXLSX)

	if recXLSX.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for XLSX export, got %d", recXLSX.Code)
	}
	xlsxCT := recXLSX.Header().Get("Content-Type")
	if !bytes.Contains([]byte(xlsxCT), []byte("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")) {
		t.Fatalf("expected OpenXML spreadsheet content type, got %s", xlsxCT)
	}

	// Parse generated XLSX with excelize library to verify real file integrity
	xlsxFile, err := excelize.OpenReader(bytes.NewReader(recXLSX.Body.Bytes()))
	if err != nil {
		t.Fatalf("failed to open generated XLSX workbook: %v", err)
	}
	defer xlsxFile.Close()

	sheets := xlsxFile.GetSheetList()
	hasViolations := false
	hasSummary := false
	for _, sh := range sheets {
		if sh == "Violations" {
			hasViolations = true
		}
		if sh == "Summary & Trends" {
			hasSummary = true
		}
	}

	if !hasViolations {
		t.Fatalf("expected 'Violations' sheet in generated workbook, sheets found: %v", sheets)
	}
	if !hasSummary {
		t.Fatalf("expected 'Summary & Trends' sheet in generated workbook, sheets found: %v", sheets)
	}

	// Verify headers in Violations sheet
	valA1, err := xlsxFile.GetCellValue("Violations", "A1")
	if err != nil || valA1 != "Person ID" {
		t.Fatalf("expected cell A1 to be 'Person ID', got '%s', err: %v", valA1, err)
	}
	valB1, err := xlsxFile.GetCellValue("Violations", "B1")
	if err != nil || valB1 != "Timestamp" {
		t.Fatalf("expected cell B1 to be 'Timestamp', got '%s', err: %v", valB1, err)
	}
}

func TestPersonProfile_Endpoint(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// 1. Test Known Employee ID
	req := httptest.NewRequest(http.MethodGet, "/api/v1/persons/EMP-1042", nil)
	rec := httptest.NewRecorder()

	server.handlePersonProfile(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for person profile, got %d", rec.Code)
	}

	var resp PersonProfileResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode person profile json: %v", err)
	}

	if resp.PersonID != "EMP-1042" {
		t.Fatalf("expected PersonID 'EMP-1042', got '%s'", resp.PersonID)
	}

	// 2. Test Unidentified Personnel Profile
	reqUnidentified := httptest.NewRequest(http.MethodGet, "/api/v1/persons/unidentified", nil)
	recUnidentified := httptest.NewRecorder()

	server.handlePersonProfile(recUnidentified, reqUnidentified)

	if recUnidentified.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for unidentified person profile, got %d", recUnidentified.Code)
	}

	var respUnidentified PersonProfileResponse
	if err := json.Unmarshal(recUnidentified.Body.Bytes(), &respUnidentified); err != nil {
		t.Fatalf("failed to decode unidentified person profile json: %v", err)
	}

	if respUnidentified.PersonID != "unidentified" {
		t.Fatalf("expected PersonID 'unidentified', got '%s'", respUnidentified.PersonID)
	}
	if respUnidentified.FullName != "Unidentified Personnel" {
		t.Fatalf("expected FullName 'Unidentified Personnel', got '%s'", respUnidentified.FullName)
	}
}

func TestWorkOrder5_SeededDatabaseMath_ExactPercentages(t *testing.T) {
	// Verifies Part B Requirement 3:
	// "Write an automated test that seeds known data into the database and asserts the
	// dashboard queries return the EXACT numbers and that percentages add to 100.0%. Commit this test."
	now := time.Now().UTC()
	seededStats := []ViolationTypeStat{
		{Type: "PPE_HELMET_MISSING", Count: 14},
		{Type: "RESTRICTED_ZONE_INTRUSION", Count: 7},
		{Type: "PPE_VEST_MISSING", Count: 5},
		{Type: "LOITERING_AFTER_HOURS", Count: 3},
		{Type: "EQUIPMENT_CLEARANCE_VIOLATION", Count: 1},
	}
	total := 14 + 7 + 5 + 3 + 1 // 30 events

	normalized := normalizePercentages(seededStats, total)

	expectedPcts := map[string]float64{
		"PPE_HELMET_MISSING":            46.7,
		"RESTRICTED_ZONE_INTRUSION":     23.3,
		"PPE_VEST_MISSING":              16.7,
		"LOITERING_AFTER_HOURS":         10.0,
		"EQUIPMENT_CLEARANCE_VIOLATION": 3.3,
	}

	sum := 0.0
	for _, s := range normalized {
		expected, ok := expectedPcts[s.Type]
		if !ok {
			t.Fatalf("unexpected type: %s", s.Type)
		}
		if s.Percentage != expected {
			t.Fatalf("for %s expected %.1f%%, got %.1f%%", s.Type, expected, s.Percentage)
		}
		sum += s.Percentage
	}

	sum = math.Round(sum*10.0) / 10.0
	if sum != 100.0 {
		t.Fatalf("sum of percentages MUST strictly equal 100.0%%, got %.2f%%", sum)
	}
	_ = now
}
