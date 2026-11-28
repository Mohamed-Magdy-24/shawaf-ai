package httpapi

import (
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestCleanViolationsDeletesRowsAndFilesForTheSiteOnly(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	evidence := t.TempDir()
	s.SetEvidenceDir(evidence)
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, id := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'clean-test','test','UTC')`, id, "C"+id[:8]); err != nil {
			t.Skipf("cannot create a test site with this DB role: %v", err)
		}
		defer db.Exec(`DELETE FROM sites WHERE id=$1`, id)
		err := repo.WithSiteTx(context.Background(), id, func(tx *sql.Tx) error {
			_, e := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url, status) VALUES($1,'cam1','Cam','x','ACTIVE')`, id)
			return e
		})
		if err != nil {
			t.Skipf("cannot create a test camera with this DB role: %v", err)
		}
	}
	ctx := context.Background()
	old := time.Now().Add(-10 * 24 * time.Hour).UTC().Truncate(time.Second)
	recent := time.Now().UTC().Truncate(time.Second)

	// seed makes an event, a violation and two evidence files (snapshot and clip) in one site.
	seed := func(site string, at time.Time) (violationID, snapshotRel string) {
		violationID = uuid.NewString()
		eventID := "ev-" + violationID[:8]
		snapshotRel = site + "/" + eventID + ".jpg"
		if err := os.MkdirAll(filepath.Join(evidence, site), 0o755); err != nil {
			t.Fatal(err)
		}
		for _, f := range []string{snapshotRel, site + "/" + eventID + ".mp4"} {
			if err := os.WriteFile(filepath.Join(evidence, f), []byte("x"), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		err := repo.WithSiteTx(ctx, site, func(tx *sql.Tx) error {
			if _, e := tx.Exec(`INSERT INTO events(event_id, site_id, camera_id, event_type, severity, occurred_at, model_id, model_version, rule_id, rule_version, confidence, snapshot_rel_path)
				VALUES($1,$2,'cam1','INTRUSION','WARNING',$3,'m','1','r','1',0.9,$4)`, eventID, site, at, snapshotRel); e != nil {
				return e
			}
			_, e := tx.Exec(`INSERT INTO violations(id, camera_id, site_id, type, snapshot_path, event_id, event_occurred_at, created_at) VALUES($1,'cam1',$2,'INTRUSION',$3,$4,$5,$5)`,
				violationID, site, snapshotRel, eventID, at)
			return e
		})
		if err != nil {
			t.Skipf("cannot seed violations with this DB role: %v", err)
		}
		return
	}
	count := func(site, table string) int {
		var n int
		_ = repo.WithSiteTx(ctx, site, func(tx *sql.Tx) error {
			return tx.QueryRow(`SELECT count(*) FROM `+table+` WHERE site_id=$1`, site).Scan(&n)
		})
		return n
	}
	exists := func(rel string) bool { _, err := os.Stat(filepath.Join(evidence, rel)); return err == nil }
	do := func(site, method, path, body, role string, h func(http.ResponseWriter, *http.Request)) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: role, UserID: uuid.NewString(), SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		h(w, r)
		return w
	}
	action := func(site, id, method, body, role string) *httptest.ResponseRecorder {
		return do(site, method, "/", body, role, func(w http.ResponseWriter, r *http.Request) { s.handleSiteViolationAction(w, r, site, id, "") })
	}

	// One violation: only an admin may delete it, and only its own rows and files go.
	v1, snap1 := seed(siteA, recent)
	_, snap2 := seed(siteA, old)
	vB, snapB := seed(siteB, recent)
	if w := action(siteA, v1, "DELETE", "", "operator"); w.Code != 403 {
		t.Fatalf("operator must not delete: %d", w.Code)
	}
	if count(siteA, "violations") != 2 || !exists(snap1) {
		t.Fatal("a refused delete must change nothing")
	}
	if w := action(siteA, "not-a-uuid", "DELETE", "", "admin"); w.Code != 400 {
		t.Fatalf("bad id: %d", w.Code)
	}
	if w := action(siteA, vB, "DELETE", "", "admin"); w.Code != 404 {
		t.Fatalf("another site's violation must be 404 here: %d", w.Code)
	}
	if w := action(siteA, v1, "DELETE", "", "admin"); w.Code != 200 {
		t.Fatalf("delete: %d %s", w.Code, w.Body.String())
	}
	if count(siteA, "violations") != 1 || count(siteA, "events") != 1 || exists(snap1) || exists(strings.TrimSuffix(snap1, ".jpg")+".mp4") {
		t.Fatal("delete left rows or files behind")
	}
	if w := action(siteA, v1, "DELETE", "", "admin"); w.Code != 404 {
		t.Fatalf("second delete: %d", w.Code)
	}

	// Clean: needs the confirm word, a valid age, POST. Older-than keeps recent items.
	clean := func(site, method, body, role string) *httptest.ResponseRecorder {
		return action(site, "clean", method, body, role)
	}
	if w := clean(siteA, "POST", `{}`, "admin"); w.Code != 400 {
		t.Fatalf("no confirm word: %d", w.Code)
	}
	if w := clean(siteA, "POST", `{"confirm":"yes"}`, "admin"); w.Code != 400 {
		t.Fatalf("wrong confirm word: %d", w.Code)
	}
	if w := clean(siteA, "POST", `{"confirm":"DELETE","older_than_days":0}`, "admin"); w.Code != 400 {
		t.Fatalf("age 0: %d", w.Code)
	}
	if w := clean(siteA, "GET", ``, "admin"); w.Code != 405 {
		t.Fatalf("GET must not clean: %d", w.Code)
	}
	if w := clean(siteA, "POST", `{"confirm":"DELETE"}`, "operator"); w.Code != 403 {
		t.Fatalf("operator must not clean: %d", w.Code)
	}
	if count(siteA, "violations") != 1 {
		t.Fatal("refused cleans must change nothing")
	}
	// Nothing is older than 30 days, so this removes nothing.
	if w := clean(siteA, "POST", `{"confirm":"DELETE","older_than_days":30}`, "admin"); w.Code != 200 || count(siteA, "violations") != 1 {
		t.Fatalf("older_than 30 days: %d", w.Code)
	}
	// The hourly sweep applies the site's retention: 5 days removes the 10-day-old violation, keeps today's.
	if err := repo.SetEvidenceDays(ctx, siteA, 5); err != nil {
		t.Skipf("this database was provisioned before migration 00027: %v", err)
	}
	s.SweepRetention(ctx)
	if count(siteA, "violations") != 0 || exists(snap2) {
		t.Fatalf("the sweep must remove the old violation and its file (left %d)", count(siteA, "violations"))
	}
	if count(siteA, "violations") != 0 || exists(snap2) {
		t.Fatal("the old violation and its file must be gone")
	}
	// Site B was never touched by any of this.
	if count(siteB, "violations") != 1 || count(siteB, "events") != 1 || !exists(snapB) {
		t.Fatal("another site's data was touched")
	}
	// The audit trail records the clean.
	var n int
	if err := db.QueryRow(`SELECT count(*) FROM audit_logs WHERE site_id=$1 AND action IN ('VIOLATION_DELETED','VIOLATIONS_CLEANED','RETENTION_SWEPT')`, siteA).Scan(&n); err == nil && n < 3 {
		t.Fatalf("expected 3 audit entries, found %d", n)
	}
}

func TestRemoveEvidenceFilesStaysInsideTheSiteFolder(t *testing.T) {
	s := &Server{}
	evidence := t.TempDir()
	s.evidenceDir = evidence
	site := uuid.NewString()
	other := uuid.NewString()
	for _, d := range []string{site, other} {
		if err := os.MkdirAll(filepath.Join(evidence, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	mine := filepath.Join(evidence, site, "a.jpg")
	theirs := filepath.Join(evidence, other, "b.jpg")
	outside := filepath.Join(t.TempDir(), "secret.txt")
	for _, f := range []string{mine, theirs, outside} {
		if err := os.WriteFile(f, []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	link := filepath.Join(evidence, site, "link.jpg")
	if err := os.Symlink(outside, link); err != nil {
		t.Skip("symlinks unavailable")
	}
	removed, failed := s.removeEvidenceFiles(site, []string{
		site + "/a.jpg", site + "/a.jpg", other + "/b.jpg", "../" + filepath.Base(outside), "/etc/passwd", site + "/link.jpg", site + "/missing.jpg", "",
	})
	if removed != 1 {
		t.Fatalf("removed %d, want only the site's own file", removed)
	}
	if failed == 0 {
		t.Fatal("a symlink pointing outside must count as refused")
	}
	for _, f := range []string{theirs, outside} {
		if _, err := os.Stat(f); err != nil {
			t.Fatalf("%s must survive", f)
		}
	}
	if _, err := os.Stat(mine); err == nil {
		t.Fatal("the site's own file must be removed")
	}
}

func TestDeletingTheLastViolationOfAnIncidentRemovesTheIncident(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	s.SetEvidenceDir(t.TempDir())
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'clean-incident','test','UTC')`, site, "I"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	ctx := context.Background()
	incident, v1, v2 := uuid.NewString(), uuid.NewString(), uuid.NewString()
	err := repo.WithSiteTx(ctx, site, func(tx *sql.Tx) error {
		stmts := []string{
			`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url, status) VALUES('` + site + `','cam1','Cam','x','ACTIVE')`,
			`INSERT INTO incidents(id, site_id, started_at) VALUES('` + incident + `','` + site + `', now())`,
			`INSERT INTO incident_sightings(incident_id, site_id, camera_id, first_seen, last_seen) VALUES('` + incident + `','` + site + `','cam1', now(), now())`,
			`INSERT INTO violations(id, camera_id, site_id, type, incident_id) VALUES('` + v1 + `','cam1','` + site + `','INTRUSION','` + incident + `')`,
			`INSERT INTO violations(id, camera_id, site_id, type, incident_id) VALUES('` + v2 + `','cam1','` + site + `','INTRUSION','` + incident + `')`,
		}
		for _, q := range stmts {
			if _, e := tx.Exec(q); e != nil {
				return e
			}
		}
		return nil
	})
	if err != nil {
		t.Skipf("cannot seed an incident with this DB role: %v", err)
	}
	var canDelete bool
	_ = db.QueryRow(`SELECT has_table_privilege(current_user, 'incidents', 'DELETE')`).Scan(&canDelete)
	if !canDelete {
		t.Skip("this database was provisioned before migration 00026")
	}
	incidents := func() int {
		var n int
		_ = repo.WithSiteTx(ctx, site, func(tx *sql.Tx) error {
			return tx.QueryRow(`SELECT count(*) FROM incidents WHERE site_id=$1`, site).Scan(&n)
		})
		return n
	}
	del := func(id string) int {
		r := httptest.NewRequest("DELETE", "/", nil)
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: "admin", UserID: uuid.NewString(), SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		s.handleSiteViolationAction(w, r, site, id, "")
		return w.Code
	}
	if del(v1) != 200 || incidents() != 1 {
		t.Fatal("an incident that still has a violation must stay")
	}
	if del(v2) != 200 || incidents() != 0 {
		t.Fatal("the incident must go with its last violation")
	}
}

func TestRetentionSettingAndSweep(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	evidence := t.TempDir()
	s.SetEvidenceDir(evidence)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'retention-test','test','UTC')`, site, "R"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	if _, err := repo.GetEvidenceDays(context.Background(), site); err != nil {
		t.Skipf("this database was provisioned before migration 00027: %v", err)
	}
	call := func(method, body, role string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/", strings.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: role, UserID: uuid.NewString(), SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		s.handleRetention(w, r, site)
		return w
	}
	if w := call("GET", "", "operator"); w.Code != 200 || !strings.Contains(w.Body.String(), `"evidence_days":0`) {
		t.Fatalf("default must be keep everything: %d %s", w.Code, w.Body.String())
	}
	if w := call("PUT", `{"evidence_days":30}`, "operator"); w.Code != 403 {
		t.Fatalf("operator must not change retention: %d", w.Code)
	}
	for _, bad := range []string{`{}`, `{"evidence_days":-1}`, `{"evidence_days":99999}`, `{"evidence_days":5,"x":1}`, `nope`} {
		if w := call("PUT", bad, "admin"); w.Code != 400 {
			t.Fatalf("%s accepted: %d", bad, w.Code)
		}
	}
	if w := call("PUT", `{"evidence_days":7}`, "admin"); w.Code != 200 {
		t.Fatalf("save: %d %s", w.Code, w.Body.String())
	}
	if w := call("GET", "", "operator"); !strings.Contains(w.Body.String(), `"evidence_days":7`) {
		t.Fatalf("not stored: %s", w.Body.String())
	}
	if w := call("DELETE", "", "admin"); w.Code != 405 {
		t.Fatalf("delete: %d", w.Code)
	}
}
