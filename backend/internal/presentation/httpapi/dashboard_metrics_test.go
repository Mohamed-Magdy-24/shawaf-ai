package httpapi

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"math"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	_ "github.com/lib/pq"
	"github.com/xuri/excelize/v2"
)

// redactDSN masks credentials in database connection strings for safe error reporting
func redactDSN(dsn string) string {
	u, err := url.Parse(dsn)
	if err != nil {
		return "[REDACTED_DSN]"
	}
	if u.User != nil {
		if _, hasPass := u.User.Password(); hasPass {
			u.User = url.UserPassword(u.User.Username(), "REDACTED")
		}
	}
	return u.String()
}

// lastTestDB is the pool most recently returned by getTestDB, for test helpers that have no *testing.T.
var lastTestDB *sql.DB

// getTestDB connects to real PostgreSQL in Docker (or localhost) without hardcoded secrets
func getTestDB(t *testing.T) *sql.DB {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		dsn = os.Getenv("DATABASE_URL")
	}
	if dsn == "" {
		pw := os.Getenv("POSTGRES_RUNTIME_PASSWORD")
		if pw == "" {
			pw = os.Getenv("APP_RUNTIME_PASSWORD")
		}
		if pw == "" {
			t.Fatal("POSTGRES_DSN, DATABASE_URL, or POSTGRES_RUNTIME_PASSWORD/APP_RUNTIME_PASSWORD environment variable must be provided for integration tests; hardcoded password fallbacks are forbidden")
		}
		host := os.Getenv("POSTGRES_HOST")
		if host == "" {
			host = "localhost"
		}
		port := os.Getenv("POSTGRES_PORT")
		if port == "" {
			port = "5432"
		}
		user := os.Getenv("POSTGRES_USER")
		if user == "" {
			user = "app_runtime"
		}
		dbName := os.Getenv("POSTGRES_DB")
		if dbName == "" {
			dbName = "surveillance"
		}
		dsn = fmt.Sprintf("postgres://%s:%s@%s:%s/%s?sslmode=disable", user, pw, host, port, dbName)
	}

	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatalf("failed to open test database connection: %v", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	if err := db.PingContext(ctx); err != nil {
		// Try fallback to container host 'postgres' or 'surv_postgres' if host was localhost
		if strings.Contains(dsn, "localhost") {
			for _, altHost := range []string{"postgres", "surv_postgres"} {
				fallbackDSN := strings.Replace(dsn, "localhost", altHost, 1)
				dbFallback, err2 := sql.Open("postgres", fallbackDSN)
				if err2 == nil && dbFallback.PingContext(ctx) == nil {
					return dbFallback
				}
			}
		}
		t.Fatalf("Real PostgreSQL is not reachable at %s: %v", redactDSN(dsn), err)
	}

	ensureTestSites(t, db)
	lastTestDB = db
	return db
}

// ensureTestSites creates the two fixed-ID test sites. Production schemas seed no sites
// (migration 00009), so tests own their fixtures. Existing rows are left untouched.
func ensureTestSites(t *testing.T, db *sql.DB) {
	t.Helper()
	for i, id := range []string{"11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"} {
		code := fmt.Sprintf("TST%d", i+1)
		if _, err := db.Exec(`INSERT INTO sites (id, name, location, code, timezone, is_active) VALUES ($1,$2,$2,$3,'UTC',true) ON CONFLICT DO NOTHING`, id, "Test site "+code, code); err != nil {
			t.Fatalf("test site fixture: %v", err)
		}
	}
}

func withClaims(req *http.Request, siteIDs []string, role string) *http.Request {
	claims := &UserClaims{
		UserID:   "10000000-0000-0000-0000-000000000001",
		SiteIDs:  siteIDs,
		Role:     role,
		FullName: "Test Security Operator",
	}
	return req.WithContext(context.WithValue(req.Context(), "user_claims", claims))
}

// TestEmptyDatabase_AnalyticsEndpoints tests that every analytics endpoint returns a proper empty state
// from a REAL database with 0 records, never fake numbers and never an error.
func TestEmptyDatabase_AnalyticsEndpoints(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()

	emptySiteID := "22222222-2222-2222-2222-222222222222" // RNF site

	// Clean out any existing violations for this test site using app.site_id RLS
	ctx := context.Background()
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatalf("failed to begin tx: %v", err)
	}
	_, _ = tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", emptySiteID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM violations WHERE site_id = $1", emptySiteID)
	_ = tx.Commit()

	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// 1. Dashboard Metrics on Empty Database
	req := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+emptySiteID, nil), []string{emptySiteID}, "admin")
	rec := httptest.NewRecorder()
	server.handleAnalyticsDashboard(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for empty DB dashboard, got %d: %s", rec.Code, rec.Body.String())
	}

	var dashResp AnalyticsDashboardResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &dashResp); err != nil {
		t.Fatalf("failed to parse dashboard JSON: %v", err)
	}

	if dashResp.TotalToday != 0 {
		t.Fatalf("expected TotalToday=0, got %d (fake data detected!)", dashResp.TotalToday)
	}
	if dashResp.TotalWeek != 0 {
		t.Fatalf("expected TotalWeek=0, got %d", dashResp.TotalWeek)
	}
	if dashResp.TotalMonth != 0 {
		t.Fatalf("expected TotalMonth=0, got %d", dashResp.TotalMonth)
	}
	if dashResp.DetectionRate != 0.0 || dashResp.FalsePositiveRate != 0.0 || dashResp.ResolutionRate != 0.0 {
		t.Fatalf("expected 0.0 rates on empty DB, got det=%.1f, fp=%.1f, res=%.1f",
			dashResp.DetectionRate, dashResp.FalsePositiveRate, dashResp.ResolutionRate)
	}
	if len(dashResp.ByType) != 0 {
		t.Fatalf("expected 0 ByType stats on empty DB, got %d", len(dashResp.ByType))
	}
	if len(dashResp.ByStatus) != 0 {
		t.Fatalf("expected 0 ByStatus stats on empty DB, got %d", len(dashResp.ByStatus))
	}
	if len(dashResp.RecentViolations) != 0 {
		t.Fatalf("expected 0 RecentViolations on empty DB, got %d", len(dashResp.RecentViolations))
	}
	if len(dashResp.RepeatOffenders) != 0 {
		t.Fatalf("expected 0 RepeatOffenders on empty DB, got %d", len(dashResp.RepeatOffenders))
	}

	// 2. Violations List on Empty Database
	reqV := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/violations?site_id="+emptySiteID, nil), []string{emptySiteID}, "admin")
	recV := httptest.NewRecorder()
	server.handleViolations(recV, reqV)

	if recV.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for empty violations list, got %d", recV.Code)
	}
	var vList struct {
		Data  []Violation `json:"data"`
		Total int         `json:"total"`
	}
	if err := json.Unmarshal(recV.Body.Bytes(), &vList); err != nil {
		t.Fatalf("failed to decode violations list JSON: %v", err)
	}
	if vList.Total != 0 || len(vList.Data) != 0 {
		t.Fatalf("expected 0 violations on empty site, got %d", vList.Total)
	}

	// 3. Person Profile on Empty Database
	reqP := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/persons/unidentified", nil), []string{emptySiteID}, "admin")
	recP := httptest.NewRecorder()
	server.handlePersonProfile(recP, reqP)

	if recP.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for empty person profile, got %d", recP.Code)
	}

	// 4. Report CSV Export on Empty Database
	reqCSV := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?format=csv&site_id="+emptySiteID, nil), []string{emptySiteID}, "admin")
	recCSV := httptest.NewRecorder()
	server.handleReportsExport(recCSV, reqCSV)

	if recCSV.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for empty CSV export, got %d", recCSV.Code)
	}
	lines := bytes.Split(bytes.TrimSpace(recCSV.Body.Bytes()), []byte("\n"))
	if len(lines) != 1 {
		t.Fatalf("expected exactly 1 header line in empty CSV export, got %d lines: %s", len(lines), recCSV.Body.String())
	}

	// 5. Report XLSX Export on Empty Database
	reqXLSX := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?format=xlsx&site_id="+emptySiteID, nil), []string{emptySiteID}, "admin")
	recXLSX := httptest.NewRecorder()
	server.handleReportsExport(recXLSX, reqXLSX)

	if recXLSX.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for empty XLSX export, got %d", recXLSX.Code)
	}
	xlFile, err := excelize.OpenReader(bytes.NewReader(recXLSX.Body.Bytes()))
	if err != nil {
		t.Fatalf("failed to open empty XLSX export: %v", err)
	}
	defer xlFile.Close()

	totalExportedVal, _ := xlFile.GetCellValue("Summary & Trends", "B6")
	if totalExportedVal != "0" {
		t.Fatalf("expected Total Violations Exported = 0 in empty workbook summary, got '%s'", totalExportedVal)
	}
}

// TestIntegration_RealPostgres_SeededViolationsAndDashboard tests live Postgres integration:
// Inserts known violation rows, asserts exact counts from live queries, and verifies percentages sum to 100.0%.
func TestIntegration_RealPostgres_SeededViolationsAndDashboard(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()

	testSiteID := "11111111-1111-1111-1111-111111111111" // BNF site
	ctx := context.Background()

	// Clean out existing violations for BNF test site
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatalf("failed to begin tx: %v", err)
	}
	_, _ = tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", testSiteID)
	_, _ = tx.ExecContext(ctx, "DELETE FROM violations WHERE site_id = $1", testSiteID)
	_ = tx.Commit()

	// Seed exactly 30 known violations:
	// - 14 PPE_HELMET_MISSING
	// - 7 RESTRICTED_ZONE_INTRUSION
	// - 5 PPE_VEST_MISSING
	// - 3 LOITERING_AFTER_HOURS
	// - 1 EQUIPMENT_CLEARANCE_VIOLATION
	type seedSpec struct {
		vType    string
		count    int
		status   string
		personID *string
		cameraID string
	}

	p1 := "EMP-1042"
	p2 := "EMP-2089"

	specs := []seedSpec{
		{vType: "PPE_HELMET_MISSING", count: 8, status: "RESOLVED", personID: &p1, cameraID: "bnf_cam_01"},
		{vType: "PPE_HELMET_MISSING", count: 6, status: "ACKNOWLEDGED", personID: &p1, cameraID: "bnf_cam_01"},
		{vType: "RESTRICTED_ZONE_INTRUSION", count: 4, status: "ACKNOWLEDGED", personID: &p2, cameraID: "bnf_cam_02"},
		{vType: "RESTRICTED_ZONE_INTRUSION", count: 3, status: "NEW", personID: nil, cameraID: "bnf_cam_02"},
		{vType: "PPE_VEST_MISSING", count: 5, status: "NEW", personID: nil, cameraID: "bnf_cam_01"},
		{vType: "LOITERING_AFTER_HOURS", count: 3, status: "RESOLVED", personID: &p2, cameraID: "bnf_cam_02"},
		{vType: "EQUIPMENT_CLEARANCE_VIOLATION", count: 1, status: "RESOLVED", personID: nil, cameraID: "bnf_cam_01"},
	}

	totalSeeded := 0
	now := time.Now().UTC()

	txSeed, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatalf("failed to begin seed tx: %v", err)
	}
	_, _ = txSeed.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", testSiteID)

	for _, sp := range specs {
		for i := 0; i < sp.count; i++ {
			vid := uuid.New().String()
			createdTime := now.Add(-time.Duration(i*2) * time.Hour) // within last 48h
			insertQ := `INSERT INTO violations
				(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at, acknowledged_by, acknowledged_at, resolved_by, resolved_at)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14)`

			var ackBy, resBy *string
			var ackAt, resAt *time.Time
			opName := "sec_mgr_bnf"
			if sp.status == "ACKNOWLEDGED" || sp.status == "RESOLVED" {
				ackBy = &opName
				ackAt = &createdTime
			}
			if sp.status == "RESOLVED" {
				resBy = &opName
				resAt = &createdTime
			}

			_, err := txSeed.ExecContext(ctx, insertQ, vid, sp.personID, sp.cameraID, testSiteID, sp.vType,
				fmt.Sprintf("snapshots/%s.jpg", vid), sp.status, "Integration test seeded", createdTime, createdTime,
				ackBy, ackAt, resBy, resAt)
			if err != nil {
				_ = txSeed.Rollback()
				t.Fatalf("failed to insert seed violation: %v", err)
			}
			totalSeeded++
		}
	}
	if err := txSeed.Commit(); err != nil {
		t.Fatalf("failed to commit seed tx: %v", err)
	}

	if totalSeeded != 30 {
		t.Fatalf("expected 30 seeded violations, got %d", totalSeeded)
	}

	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// Query live analytics dashboard for the seeded site
	reqDash := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+testSiteID, nil), []string{testSiteID}, "admin")
	recDash := httptest.NewRecorder()
	server.handleAnalyticsDashboard(recDash, reqDash)

	if recDash.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for dashboard, got %d: %s", recDash.Code, recDash.Body.String())
	}

	var resp AnalyticsDashboardResponse
	if err := json.Unmarshal(recDash.Body.Bytes(), &resp); err != nil {
		t.Fatalf("failed to decode dashboard JSON: %v", err)
	}

	// 1. Verify exact total counts
	if resp.TotalMonth != 30 {
		t.Fatalf("expected TotalMonth=30, got %d", resp.TotalMonth)
	}
	if resp.TotalWeek != 30 {
		t.Fatalf("expected TotalWeek=30, got %d", resp.TotalWeek)
	}

	// 2. Verify ByType exact counts and percentages sum to strictly 100.0%
	if len(resp.ByType) != 5 {
		t.Fatalf("expected 5 violation types, got %d", len(resp.ByType))
	}

	expectedTypeCounts := map[string]int{
		"PPE_HELMET_MISSING":            14,
		"RESTRICTED_ZONE_INTRUSION":     7,
		"PPE_VEST_MISSING":              5,
		"LOITERING_AFTER_HOURS":         3,
		"EQUIPMENT_CLEARANCE_VIOLATION": 1,
	}

	sumPct := 0.0
	for _, st := range resp.ByType {
		expCnt, ok := expectedTypeCounts[st.Type]
		if !ok {
			t.Fatalf("unexpected type in dashboard: %s", st.Type)
		}
		if st.Count != expCnt {
			t.Fatalf("expected count %d for %s, got %d", expCnt, st.Type, st.Count)
		}
		sumPct += st.Percentage
	}
	sumPct = math.Round(sumPct*10.0) / 10.0
	if sumPct != 100.0 {
		t.Fatalf("sum of ByType percentages MUST strictly equal 100.0%%, got %.2f%%", sumPct)
	}

	// 3. Verify ByStatus exact counts and percentages sum to strictly 100.0%
	expectedStatusCounts := map[string]int{
		"RESOLVED":     12, // 8 helmet + 3 loitering + 1 equipment
		"ACKNOWLEDGED": 10, // 6 helmet + 4 zone
		"NEW":          8,  // 3 zone + 5 vest
	}

	sumStatusPct := 0.0
	for _, st := range resp.ByStatus {
		expCnt, ok := expectedStatusCounts[st.Status]
		if !ok {
			t.Fatalf("unexpected status in dashboard: %s", st.Status)
		}
		if st.Count != expCnt {
			t.Fatalf("expected count %d for status %s, got %d", expCnt, st.Status, st.Count)
		}
		sumStatusPct += st.Percentage
	}
	sumStatusPct = math.Round(sumStatusPct*10.0) / 10.0
	if sumStatusPct != 100.0 {
		t.Fatalf("sum of ByStatus percentages MUST strictly equal 100.0%%, got %.2f%%", sumStatusPct)
	}

	// 4. Verify Resolution Rate & Detection Rate
	// Resolution rate = 12 / 30 = 40.0%
	// False positive rate = 0 / 30 = 0.0%
	// Detection rate = 30 / 30 = 100.0%
	if resp.ResolutionRate != 40.0 {
		t.Fatalf("expected ResolutionRate=40.0%%, got %.1f%%", resp.ResolutionRate)
	}
	if resp.FalsePositiveRate != 0.0 {
		t.Fatalf("expected FalsePositiveRate=0.0%%, got %.1f%%", resp.FalsePositiveRate)
	}
	if resp.DetectionRate != 100.0 {
		t.Fatalf("expected DetectionRate=100.0%%, got %.1f%%", resp.DetectionRate)
	}

	// 5. Verify Repeat Offenders
	hasP1 := false
	for _, ro := range resp.RepeatOffenders {
		if ro.PersonID == p1 {
			hasP1 = true
			if ro.ViolationCount != 14 {
				t.Fatalf("expected 14 violations for %s, got %d", p1, ro.ViolationCount)
			}
			if !ro.IsRepeatOffender {
				t.Fatalf("expected %s to be flagged as repeat offender (>3 in 7d)", p1)
			}
		}
	}
	if !hasP1 {
		t.Fatalf("expected repeat offenders list to contain %s", p1)
	}

	// Verify RepeatOffenders sorting (top repeat offender must have highest count)
	if len(resp.RepeatOffenders) > 0 {
		if resp.RepeatOffenders[0].PersonID != p1 || resp.RepeatOffenders[0].ViolationCount != 14 {
			t.Fatalf("expected top repeat offender to be %s with 14 violations, got %s with %d",
				p1, resp.RepeatOffenders[0].PersonID, resp.RepeatOffenders[0].ViolationCount)
		}
		for i := 1; i < len(resp.RepeatOffenders); i++ {
			if resp.RepeatOffenders[i].ViolationCount > resp.RepeatOffenders[i-1].ViolationCount {
				t.Fatalf("repeat offenders not sorted descending by count: [%d]=%d > [%d]=%d",
					i, resp.RepeatOffenders[i].ViolationCount, i-1, resp.RepeatOffenders[i-1].ViolationCount)
			}
		}
	}

	// Verify MostActiveCameras sorting (most active camera first)
	if len(resp.MostActiveCameras) > 0 {
		for i := 1; i < len(resp.MostActiveCameras); i++ {
			if resp.MostActiveCameras[i].Count > resp.MostActiveCameras[i-1].Count {
				t.Fatalf("most active cameras not sorted descending by count: [%d]=%d > [%d]=%d",
					i, resp.MostActiveCameras[i].Count, i-1, resp.MostActiveCameras[i-1].Count)
			}
		}
	}

	// Verify Custom Range Selector
	customStartStr := now.Add(-24 * time.Hour).Format("2006-01-02")
	customEndStr := now.Format("2006-01-02")
	reqCustom := withClaims(httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/analytics/dashboard?site_id=%s&range=custom&start_date=%s&end_date=%s", testSiteID, customStartStr, customEndStr), nil), []string{testSiteID}, "admin")
	recCustom := httptest.NewRecorder()
	server.handleAnalyticsDashboard(recCustom, reqCustom)
	if recCustom.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for custom range dashboard, got %d", recCustom.Code)
	}
	var customResp AnalyticsDashboardResponse
	if err := json.Unmarshal(recCustom.Body.Bytes(), &customResp); err != nil {
		t.Fatalf("failed to decode custom range response: %v", err)
	}
	if len(customResp.OverTime.Custom) == 0 {
		t.Fatalf("expected non-empty OverTime.Custom buckets for custom range query")
	}

	// 6. Verify Person Profile Endpoint
	reqProf := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/persons/"+p1, nil), []string{testSiteID}, "admin")
	recProf := httptest.NewRecorder()
	server.handlePersonProfile(recProf, reqProf)

	if recProf.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for person profile, got %d", recProf.Code)
	}
	var profResp PersonProfileResponse
	if err := json.Unmarshal(recProf.Body.Bytes(), &profResp); err != nil {
		t.Fatalf("failed to decode person profile: %v", err)
	}
	if profResp.TotalViolations != 14 {
		t.Fatalf("expected 14 violations in person profile for %s, got %d", p1, profResp.TotalViolations)
	}
	if !profResp.IsRepeatOffender {
		t.Fatalf("expected IsRepeatOffender=true for %s", p1)
	}
	if len(profResp.IncidentHistory) != 14 {
		t.Fatalf("expected 14 incidents in history for %s, got %d", p1, len(profResp.IncidentHistory))
	}

	// 7. Verify Excel (.xlsx) Export with Filter
	reqExp := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?format=xlsx&site_id="+testSiteID+"&person_id="+p1, nil), []string{testSiteID}, "admin")
	recExp := httptest.NewRecorder()
	server.handleReportsExport(recExp, reqExp)

	if recExp.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for filtered xlsx export, got %d", recExp.Code)
	}
	xl, err := excelize.OpenReader(bytes.NewReader(recExp.Body.Bytes()))
	if err != nil {
		t.Fatalf("failed to parse generated filtered xlsx: %v", err)
	}
	defer xl.Close()

	// In filtered export for p1, total exported should be exactly 14
	expCntStr, _ := xl.GetCellValue("Summary & Trends", "B6")
	if expCntStr != "14" {
		t.Fatalf("expected Total Exported = 14 in filtered workbook summary, got '%s'", expCntStr)
	}

	// In Violations sheet: row 1 is header, rows 2..15 are data (14 rows)
	rows, err := xl.GetRows("Violations")
	if err != nil || len(rows) != 15 {
		t.Fatalf("expected exactly 15 rows in Violations sheet (1 header + 14 data), got %d, err: %v", len(rows), err)
	}
	for i := 1; i < len(rows); i++ {
		if rows[i][0] != p1 {
			t.Fatalf("expected row %d Person ID to be %s, got %s", i+1, p1, rows[i][0])
		}
	}
}

// TestWorkflow_ViolationTransitions tests the complete lifecycle:
// Create -> Acknowledge -> Resolve
func TestWorkflow_ViolationTransitions(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()

	testSiteID := "11111111-1111-1111-1111-111111111111"
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	ensureTestCamera(t, db, testSiteID, "bnf_cam_01")

	// 1. Create a Violation
	createPayload := map[string]interface{}{
		"site_id":       testSiteID,
		"camera_id":     "bnf_cam_01",
		"person_id":     "EMP-1042",
		"type":          "PPE_HELMET_MISSING",
		"snapshot_path": "snapshots/test_v1.jpg",
		"notes":         "Initial violation creation test",
	}
	bodyBytes, _ := json.Marshal(createPayload)
	reqCreate := withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations", bytes.NewReader(bodyBytes)), []string{testSiteID}, "admin")
	recCreate := httptest.NewRecorder()

	server.handleViolations(recCreate, reqCreate)
	if recCreate.Code != http.StatusCreated {
		t.Fatalf("expected HTTP 201 Created for violation, got %d: %s", recCreate.Code, recCreate.Body.String())
	}

	var created Violation
	if err := json.Unmarshal(recCreate.Body.Bytes(), &created); err != nil {
		t.Fatalf("failed to decode created violation: %v", err)
	}
	if created.ID == "" {
		t.Fatalf("expected non-empty UUID for created violation")
	}
	if created.Status != "NEW" {
		t.Fatalf("expected initial status 'NEW', got '%s'", created.Status)
	}

	// 2. Acknowledge Transition (JSON actor field must never override immutable operator ID)
	ackPayload := map[string]interface{}{
		"notes": "Acknowledged by shift lead",
		"actor": "forged_super_admin", // Attempt to forge actor
	}
	ackBytes, _ := json.Marshal(ackPayload)
	reqAck := withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+created.ID+"/acknowledge", bytes.NewReader(ackBytes)), []string{testSiteID}, "operator")
	recAck := httptest.NewRecorder()

	server.handleViolationItemSubRoutes(recAck, reqAck)
	if recAck.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for acknowledge transition, got %d: %s", recAck.Code, recAck.Body.String())
	}

	var acked Violation
	if err := json.Unmarshal(recAck.Body.Bytes(), &acked); err != nil {
		t.Fatalf("failed to decode acknowledged violation: %v", err)
	}
	if acked.Status != "ACKNOWLEDGED" {
		t.Fatalf("expected status 'ACKNOWLEDGED', got '%s'", acked.Status)
	}
	// Actor must be derived exclusively from immutable authenticated operator ID
	const expectedOperatorID = "10000000-0000-0000-0000-000000000001"
	if acked.AcknowledgedBy == nil || *acked.AcknowledgedBy != expectedOperatorID {
		t.Fatalf("expected AcknowledgedBy='%s', got %v (forged actor must be ignored)", expectedOperatorID, acked.AcknowledgedBy)
	}
	if acked.AcknowledgedAt == nil {
		t.Fatalf("expected non-nil AcknowledgedAt timestamp")
	}

	// 3. Resolve Transition (JSON actor field must never override immutable operator ID)
	resPayload := map[string]interface{}{
		"notes": "Employee donned helmet; issue resolved",
		"actor": "forged_super_admin",
	}
	resBytes, _ := json.Marshal(resPayload)
	reqRes := withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+created.ID+"/resolve", bytes.NewReader(resBytes)), []string{testSiteID}, "operator")
	recRes := httptest.NewRecorder()

	server.handleViolationItemSubRoutes(recRes, reqRes)
	if recRes.Code != http.StatusOK {
		t.Fatalf("expected HTTP 200 for resolve transition, got %d: %s", recRes.Code, recRes.Body.String())
	}

	var resolved Violation
	if err := json.Unmarshal(recRes.Body.Bytes(), &resolved); err != nil {
		t.Fatalf("failed to decode resolved violation: %v", err)
	}
	if resolved.Status != "RESOLVED" {
		t.Fatalf("expected status 'RESOLVED', got '%s'", resolved.Status)
	}
	if resolved.ResolvedBy == nil || *resolved.ResolvedBy != expectedOperatorID {
		t.Fatalf("expected ResolvedBy='%s', got %v (forged actor must be ignored)", expectedOperatorID, resolved.ResolvedBy)
	}
	if resolved.ResolvedAt == nil {
		t.Fatalf("expected non-nil ResolvedAt timestamp")
	}
}

// TestTenantIsolation_NegativeBoundaryChecks verifies that a site-scoped operator
// (e.g. BNF-scoped operator) can NEVER reach another tenant's data (RNF),
// by omission, by ALL, by export, by profile view, or by mutation by ID (Part 1 requirement).
func TestTenantIsolation_NegativeBoundaryChecks(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()

	bnfSiteID := "11111111-1111-1111-1111-111111111111" // BNF site
	rnfSiteID := "22222222-2222-2222-2222-222222222222" // RNF site

	ctx := context.Background()

	// Seed an RNF violation in PostgreSQL
	rnfViolationID := uuid.New().String()
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatalf("failed to begin tx: %v", err)
	}
	_, _ = tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", rnfSiteID)
	_, err = tx.ExecContext(ctx, `INSERT INTO violations 
		(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at)
		VALUES ($1, 'EMP-RNF-999', 'rnf_cam_01', $2, 'RESTRICTED_ZONE_INTRUSION', 'rnf_snap.jpg', 'NEW', 'RNF proprietary event', NOW(), NOW())
		ON CONFLICT (id) DO NOTHING`, rnfViolationID, rnfSiteID)
	if err != nil {
		tx.Rollback()
		t.Fatalf("failed to seed RNF violation: %v", err)
	}
	_ = tx.Commit()

	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")

	// BNF-scoped operator claims: allowed ONLY BNF
	bnfClaims := func(req *http.Request) *http.Request {
		return withClaims(req, []string{bnfSiteID}, "operator")
	}

	// 1. Dashboard Metrics: Omitted site_id, ALL, and RNF must fail with HTTP 403
	t.Run("DashboardMetrics_Omitted_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/dashboard/metrics", nil))
		rec := httptest.NewRecorder()
		server.handleGlobalDashboardMetrics(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for omitted site_id on dashboard metrics, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("DashboardMetrics_ALL_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/dashboard/metrics?site_id=ALL", nil))
		rec := httptest.NewRecorder()
		server.handleGlobalDashboardMetrics(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=ALL on dashboard metrics, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("DashboardMetrics_RNF_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/dashboard/metrics?site_id="+rnfSiteID, nil))
		rec := httptest.NewRecorder()
		server.handleGlobalDashboardMetrics(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for target RNF on dashboard metrics, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 2. Analytics Dashboard: Omitted, ALL, and RNF must fail with HTTP 403
	t.Run("AnalyticsDashboard_Omitted_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard", nil))
		rec := httptest.NewRecorder()
		server.handleAnalyticsDashboard(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for omitted site_id on analytics dashboard, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("AnalyticsDashboard_ALL_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id=ALL", nil))
		rec := httptest.NewRecorder()
		server.handleAnalyticsDashboard(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=ALL on analytics dashboard, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("AnalyticsDashboard_RNF_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+rnfSiteID, nil))
		rec := httptest.NewRecorder()
		server.handleAnalyticsDashboard(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=RNF on analytics dashboard, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 3. Reports Export: Omitted, ALL, and RNF must fail with HTTP 403
	t.Run("ReportsExport_Omitted_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?format=csv", nil))
		rec := httptest.NewRecorder()
		server.handleReportsExport(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for omitted site_id on reports export, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("ReportsExport_ALL_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?site_id=ALL&format=csv", nil))
		rec := httptest.NewRecorder()
		server.handleReportsExport(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=ALL on reports export, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("ReportsExport_RNF_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?site_id="+rnfSiteID+"&format=csv", nil))
		rec := httptest.NewRecorder()
		server.handleReportsExport(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=RNF on reports export, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 4. Person Profile: Omitted, ALL, and RNF must fail with HTTP 403
	t.Run("PersonProfile_Omitted_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/persons/EMP-RNF-999", nil))
		rec := httptest.NewRecorder()
		server.handlePersonProfile(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for omitted site_id on person profile, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("PersonProfile_ALL_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/persons/EMP-RNF-999?site_id=ALL", nil))
		rec := httptest.NewRecorder()
		server.handlePersonProfile(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=ALL on person profile, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("PersonProfile_RNF_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/persons/EMP-RNF-999?site_id="+rnfSiteID, nil))
		rec := httptest.NewRecorder()
		server.handlePersonProfile(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=RNF on person profile, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 5. Violations List: Omitted, ALL, and RNF must fail with HTTP 403
	t.Run("ViolationsList_Omitted_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/violations", nil))
		rec := httptest.NewRecorder()
		server.handleViolations(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for omitted site_id on violations list, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("ViolationsList_ALL_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/violations?site_id=ALL", nil))
		rec := httptest.NewRecorder()
		server.handleViolations(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=ALL on violations list, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("ViolationsList_RNF_Fails403", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/violations?site_id="+rnfSiteID, nil))
		rec := httptest.NewRecorder()
		server.handleViolations(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected HTTP 403 Forbidden for site_id=RNF on violations list, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 6. Accessing RNF Violation by ID must fail with HTTP 404 (existence not revealed)
	t.Run("GetViolationByID_RNF_Hidden404", func(t *testing.T) {
		req := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/violations/"+rnfViolationID, nil))
		rec := httptest.NewRecorder()
		server.handleViolationItemSubRoutes(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("expected HTTP 404 (cross-tenant id is not revealed) for reading RNF violation by ID, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 7. Mutating RNF Violation by ID (transitionViolation) must fail with HTTP 403 Forbidden
	t.Run("MutateViolationByID_Acknowledge_RNF_Hidden404", func(t *testing.T) {
		reqBody := bytes.NewReader([]byte(`{"notes":"Attempting unauthorized cross-tenant acknowledge"}`))
		req := bnfClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+rnfViolationID+"/acknowledge", reqBody))
		rec := httptest.NewRecorder()
		server.handleViolationItemSubRoutes(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("expected HTTP 404 (cross-tenant id is not revealed) for acknowledging RNF violation by ID, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("MutateViolationByID_Resolve_RNF_Hidden404", func(t *testing.T) {
		reqBody := bytes.NewReader([]byte(`{"notes":"Attempting unauthorized cross-tenant resolve"}`))
		req := bnfClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+rnfViolationID+"/resolve", reqBody))
		rec := httptest.NewRecorder()
		server.handleViolationItemSubRoutes(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("expected HTTP 404 (cross-tenant id is not revealed) for resolving RNF violation by ID, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("MutateViolationByID_Action_RNF_Hidden404", func(t *testing.T) {
		reqBody := bytes.NewReader([]byte(`{"action":"RESOLVE","notes":"Attempting unauthorized cross-tenant action"}`))
		req := bnfClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+rnfViolationID+"/action", reqBody))
		rec := httptest.NewRecorder()
		server.handleViolationItemSubRoutes(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("expected HTTP 404 (cross-tenant id is not revealed) for action on RNF violation by ID, got %d: %s", rec.Code, rec.Body.String())
		}
	})

	// 8. Authorized access to BNF succeeds with HTTP 200 OK
	t.Run("AuthorizedAccess_BNF_Succeeds200", func(t *testing.T) {
		reqDash := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+bnfSiteID, nil))
		recDash := httptest.NewRecorder()
		server.handleAnalyticsDashboard(recDash, reqDash)
		if recDash.Code != http.StatusOK {
			t.Fatalf("expected HTTP 200 OK for authorized BNF analytics dashboard, got %d: %s", recDash.Code, recDash.Body.String())
		}

		reqExp := bnfClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?site_id="+bnfSiteID+"&format=csv", nil))
		recExp := httptest.NewRecorder()
		server.handleReportsExport(recExp, reqExp)
		if recExp.Code != http.StatusOK {
			t.Fatalf("expected HTTP 200 OK for authorized BNF reports export, got %d: %s", recExp.Code, recExp.Body.String())
		}
	})
}
