package httpapi

import (
	"bytes"
	"database/sql"
	"encoding/csv"
	"encoding/json"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const hardeningSite = "11111111-1111-1111-1111-111111111111"

// ensureTestCamera inserts a camera fixture inside the site's row level security context.
func ensureTestCamera(t *testing.T, db *sql.DB, siteID, cameraID string) {
	t.Helper()
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`SELECT set_config('app.site_id', $1, true)`, siteID); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(`INSERT INTO cameras (site_id, camera_id, name, rtsp_sub_url) VALUES ($1,$2,$3,'enc:test') ON CONFLICT DO NOTHING`, siteID, cameraID, "Fixture "+cameraID); err != nil {
		t.Fatalf("camera fixture: %v", err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
}

func TestSpreadsheetSafeNeutralisesFormulas(t *testing.T) {
	for in, want := range map[string]string{
		"=1+1": "'=1+1", "+cmd": "'+cmd", "-2": "'-2", "@SUM(A1)": "'@SUM(A1)",
		"\tx": "'\tx", "plain": "plain", "": "", "a=b": "a=b",
	} {
		if got := spreadsheetSafe(in); got != want {
			t.Errorf("spreadsheetSafe(%q)=%q want %q", in, got, want)
		}
	}
}

// The employee export used a plain pool query, which row level security answers with zero rows.
// It must return the site's real employees and must not execute formulas in names.
func TestEmployeeExportReadsRowsUnderRLSAndNeutralisesFormulas(t *testing.T) {
	db := getTestDB(t)
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id', $1, true)`, hardeningSite)
	_, _ = tx.Exec(`DELETE FROM employees WHERE site_id=$1 AND employee_id LIKE 'EXPT-%'`, hardeningSite)
	if _, err := tx.Exec(`INSERT INTO employees (site_id, employee_id, full_name, department, source_type, is_active) VALUES ($1,'EXPT-1','=HYPERLINK("http://x","y")','OPS','MANUAL_UPLOAD',true)`, hardeningSite); err != nil {
		t.Fatal(err)
	}
	_ = tx.Commit()
	t.Cleanup(func() {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id', $1, true)`, hardeningSite)
		_, _ = tx.Exec(`DELETE FROM employees WHERE site_id=$1 AND employee_id LIKE 'EXPT-%'`, hardeningSite)
		_ = tx.Commit()
		_ = db.Close()
	})

	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	rec := httptest.NewRecorder()
	server.handleExportEmployees(rec, httptest.NewRequest(http.MethodGet, "/x", nil), hardeningSite)
	rows, err := csv.NewReader(rec.Body).ReadAll()
	if err != nil || len(rows) < 2 {
		t.Fatalf("expected header plus at least one employee row, got %v err=%v", rows, err)
	}
	found := false
	for _, r := range rows[1:] {
		if r[0] == "EXPT-1" {
			found = true
			if !strings.HasPrefix(r[2], "'=") {
				t.Fatalf("formula not neutralised: %q", r[2])
			}
		}
	}
	if !found {
		t.Fatal("seeded employee missing from export")
	}
}

func TestDashboardRejectsHugeCustomRange(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	for _, q := range []string{
		"start_date=0001-01-01&end_date=9999-12-31",
		"start_date=2020-01-01&end_date=2026-01-01",
		"start_date=garbage&end_date=2026-01-01",
		"start_date=2026-01-01",
	} {
		req := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+hardeningSite+"&"+q, nil), []string{hardeningSite}, "admin")
		rec := httptest.NewRecorder()
		server.handleAnalyticsDashboard(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s: expected 400, got %d", q, rec.Code)
		}
	}
	req := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+hardeningSite+"&start_date=2026-01-01&end_date=2026-03-01", nil), []string{hardeningSite}, "admin")
	rec := httptest.NewRecorder()
	server.handleAnalyticsDashboard(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("a normal range must work, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestReportsExportRejectsBadDatesInsteadOfEmptyFile(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	req := withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?site_id="+hardeningSite+"&start_date=not-a-date", nil), []string{hardeningSite}, "admin")
	rec := httptest.NewRecorder()
	server.handleReportsExport(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400, got %d", rec.Code)
	}
}

func TestReportsExportNeutralisesFormulaInNotes(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ensureTestCamera(t, db, hardeningSite, "fx_cam_export")
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	body, _ := json.Marshal(map[string]string{"site_id": hardeningSite, "camera_id": "fx_cam_export", "type": "ZONE_INTRUSION", "notes": "=cmd|' /C calc'!A0"})
	rec := httptest.NewRecorder()
	server.handleViolations(rec, withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations", bytes.NewReader(body)), []string{hardeningSite}, "admin"))
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	server.handleReportsExport(rec, withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/reports/export?site_id="+hardeningSite+"&camera_id=fx_cam_export", nil), []string{hardeningSite}, "admin"))
	if rec.Code != http.StatusOK {
		t.Fatalf("export: %d", rec.Code)
	}
	if strings.Contains(rec.Body.String(), ",=cmd") || !strings.Contains(rec.Body.String(), "'=cmd") {
		t.Fatalf("formula in notes not neutralised:\n%s", rec.Body.String())
	}
}

func TestCreateViolationValidation(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ensureTestCamera(t, db, hardeningSite, "fx_cam_create")
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	post := func(role string, m map[string]string) int {
		b, _ := json.Marshal(m)
		rec := httptest.NewRecorder()
		server.handleViolations(rec, withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations", bytes.NewReader(b)), []string{hardeningSite}, role))
		return rec.Code
	}
	ok := map[string]string{"site_id": hardeningSite, "camera_id": "fx_cam_create", "type": "ZONE_INTRUSION"}
	with := func(k, v string) map[string]string {
		m := map[string]string{}
		for a, b := range ok {
			m[a] = b
		}
		m[k] = v
		return m
	}
	if c := post("operator", ok); c != http.StatusForbidden {
		t.Errorf("operator must not create violations by hand: %d", c)
	}
	if c := post("admin", ok); c != http.StatusCreated {
		t.Errorf("admin valid create: %d", c)
	}
	if c := post("admin", with("status", "RESOLVED")); c != http.StatusBadRequest {
		t.Errorf("pre-resolved violation must be rejected: %d", c)
	}
	if c := post("admin", with("camera_id", "no_such_camera")); c != http.StatusBadRequest {
		t.Errorf("unknown camera must be rejected: %d", c)
	}
	if c := post("admin", with("snapshot_path", "../../etc/passwd")); c != http.StatusBadRequest {
		t.Errorf("path traversal must be rejected: %d", c)
	}
	if c := post("admin", with("notes", strings.Repeat("x", 1001))); c != http.StatusBadRequest {
		t.Errorf("oversized notes must be rejected: %d", c)
	}
}

// Repeat-offender names were looked up with a plain pool query, which RLS blanks. The dashboard
// must show the real employee name.
func TestDashboardResolvesRepeatOffenderNameUnderRLS(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ensureTestCamera(t, db, hardeningSite, "fx_cam_dash")
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id', $1, true)`, hardeningSite)
	_, _ = tx.Exec(`DELETE FROM employees WHERE site_id=$1 AND employee_id='DASHNAME-1'`, hardeningSite)
	if _, err := tx.Exec(`INSERT INTO employees (site_id, employee_id, full_name, department, source_type, is_active) VALUES ($1,'DASHNAME-1','Dash Name Person','OPS','MANUAL_UPLOAD',true)`, hardeningSite); err != nil {
		t.Fatal(err)
	}
	_ = tx.Commit()
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	b, _ := json.Marshal(map[string]string{"site_id": hardeningSite, "camera_id": "fx_cam_dash", "type": "ZONE_INTRUSION", "person_id": "DASHNAME-1"})
	rec := httptest.NewRecorder()
	server.handleViolations(rec, withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations", bytes.NewReader(b)), []string{hardeningSite}, "admin"))
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	server.handleAnalyticsDashboard(rec, withClaims(httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id="+hardeningSite, nil), []string{hardeningSite}, "admin"))
	var resp AnalyticsDashboardResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	for _, o := range resp.RepeatOffenders {
		if o.PersonID == "DASHNAME-1" {
			if o.PersonName != "Dash Name Person" {
				t.Fatalf("name not resolved: %q", o.PersonName)
			}
			return
		}
	}
	t.Fatal("offender missing from dashboard")
}

// A violation id must only be found in sites the caller may access; another site's violation is
// reported as not found, never as forbidden, so its existence is not revealed.
func TestGetViolationIsScopedToCallerSites(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ensureTestCamera(t, db, hardeningSite, "fx_cam_scope")
	server := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	b, _ := json.Marshal(map[string]string{"site_id": hardeningSite, "camera_id": "fx_cam_scope", "type": "ZONE_INTRUSION"})
	rec := httptest.NewRecorder()
	server.handleViolations(rec, withClaims(httptest.NewRequest(http.MethodPost, "/api/v1/violations", bytes.NewReader(b)), nil, "admin"))
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	var created struct {
		ID string `json:"id"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &created)
	if created.ID == "" {
		t.Fatalf("no id in %s", rec.Body.String())
	}
	get := func(role string, sites []string) int {
		rr := httptest.NewRecorder()
		server.handleGetViolation(rr, withClaims(httptest.NewRequest(http.MethodGet, "/x", nil), sites, role), created.ID)
		return rr.Code
	}
	if c := get("operator", []string{hardeningSite}); c != http.StatusOK {
		t.Errorf("own site: %d", c)
	}
	if c := get("admin", nil); c != http.StatusOK {
		t.Errorf("admin: %d", c)
	}
	if c := get("operator", []string{"22222222-2222-2222-2222-222222222222"}); c != http.StatusNotFound {
		t.Errorf("other site must be 404, got %d", c)
	}
}

func TestPresenceCacheStaysBounded(t *testing.T) {
	presenceCacheMu.Lock()
	presenceCache = make(map[string]presenceCacheEntry)
	presenceCacheMu.Unlock()
	for i := 0; i < presenceCacheMax*3; i++ {
		storePresence(strings.Repeat("a", 1)+string(rune('A'+i%26))+strings.Repeat("b", i), nil)
	}
	presenceCacheMu.RLock()
	n := len(presenceCache)
	presenceCacheMu.RUnlock()
	if n > presenceCacheMax {
		t.Fatalf("cache grew to %d", n)
	}
	storePresence("site-x", nil)
	InvalidatePresenceCache("site-x")
	presenceCacheMu.RLock()
	_, ok := presenceCache["site-x"]
	presenceCacheMu.RUnlock()
	if ok {
		t.Fatal("invalidate did not purge")
	}
}
