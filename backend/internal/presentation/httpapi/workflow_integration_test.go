package httpapi

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

// A real database test, not a fake repository or manually created violation.
func TestWorkerViolationWorkflowIntegration(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	svc := application.NewIngestionService(repo)
	site := "11111111-1111-1111-1111-111111111111"
	id := "worker-" + uuid.NewString()
	at := time.Now().UTC().Truncate(time.Microsecond)
	event, err := svc.SubmitEvent(context.Background(), &application.SubmitEventRequest{EventID: id, SiteID: site, CameraID: "bnf_cam_01", EventType: "NO_HELMET", Severity: "WARNING", OccurredAt: at, Confidence: .91})
	if err != nil {
		t.Fatal(err)
	}
	s := NewServer(db, repo, svc, nil, nil, "test_jwt_secret_32bytes_min_1234")
	var violationID string
	err = s.withSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		return tx.QueryRow(`SELECT id FROM violations WHERE site_id=$1 AND event_id=$2 AND event_occurred_at=$3`, site, id, event.OccurredAt).Scan(&violationID)
	})
	if err != nil {
		t.Fatal(err)
	}
	defer s.withSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		for _, q := range []string{`DELETE FROM violations WHERE event_id=$1`, `DELETE FROM incident_actions WHERE event_id=$1`, `DELETE FROM outbox WHERE event_id=$1`, `DELETE FROM events WHERE event_id=$1`} {
			if _, e := tx.Exec(q, id); e != nil {
				return e
			}
		}
		return nil
	})
	var operatorID string
	if err = db.QueryRow(`SELECT id FROM operators LIMIT 1`).Scan(&operatorID); err != nil {
		// The test owns its fixture: an empty install has no accounts until the IT admin bootstraps one.
		fixtureUser := "fixture-" + uuid.NewString()[:8]
		if err = accounts.Create(context.Background(), postgres.NewDBFromPool(db), fixtureUser, uuid.NewString()+uuid.NewString()); err != nil {
			t.Fatalf("account fixture: %v", err)
		}
		if err = db.QueryRow(`SELECT id FROM operators WHERE username=$1`, fixtureUser).Scan(&operatorID); err != nil {
			t.Fatalf("account fixture lookup: %v", err)
		}
		defer db.Exec(`DELETE FROM operators WHERE id=$1`, operatorID)
	}
	claims := &UserClaims{UserID: operatorID, Role: "operator", SiteIDs: []string{site}}
	request := func(path, body string) *http.Request {
		r := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
		return r.WithContext(context.WithValue(r.Context(), "user_claims", claims))
	}
	w := httptest.NewRecorder()
	s.transitionViolation(w, request("/", `{"notes":"checked camera","actor":"forged"}`), violationID, "ACKNOWLEDGED")
	if w.Code != 200 {
		t.Fatalf("ack: %d %s", w.Code, w.Body.String())
	}
	var detail Violation
	json.Unmarshal(w.Body.Bytes(), &detail)
	if detail.AcknowledgedBy == nil || *detail.AcknowledgedBy != operatorID {
		t.Fatal("actor not immutable")
	}
	// Resolve through the compatibility event action; both models must move.
	w = httptest.NewRecorder()
	s.handleIncidentAction(w, request("/", `{"note":"area safe"}`), site, id, "RESOLVE")
	if w.Code != 200 {
		t.Fatalf("resolve: %d %s", w.Code, w.Body.String())
	}
	err = s.withSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		var state, status string
		err := tx.QueryRow(`SELECT e.state,v.status FROM events e JOIN violations v ON v.site_id=e.site_id AND v.event_id=e.event_id AND v.event_occurred_at=e.occurred_at WHERE e.site_id=$1 AND e.event_id=$2`, site, id).Scan(&state, &status)
		if err == nil && (state != "RESOLVED" || status != "RESOLVED") {
			t.Fatalf("diverged: %s %s", state, status)
		}
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	// Evidence is authenticated and bound to a stored violation within a tenant directory.
	root := t.TempDir()
	s.SetEvidenceDir(root)
	filePath := filepath.Join(root, site, "test.jpg")
	if err := os.MkdirAll(filepath.Dir(filePath), 0700); err != nil {
		t.Fatal(err)
	}
	imageBytes := []byte{0xff, 0xd8, 0xff, 0xd9}
	if err := os.WriteFile(filePath, imageBytes, 0600); err != nil {
		t.Fatal(err)
	}
	err = s.withSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		_, err := tx.Exec(`UPDATE violations SET snapshot_path=$1 WHERE id=$2`, site+"/test.jpg", violationID)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	r := request("/api/v1/violations/"+violationID+"/snapshot", "")
	r.Method = http.MethodGet
	w = httptest.NewRecorder()
	s.handleViolationSnapshot(w, r, violationID)
	if w.Code != 200 || !bytes.Equal(w.Body.Bytes(), imageBytes) {
		t.Fatalf("snapshot: %d %s", w.Code, w.Body.String())
	}
	unauth := httptest.NewRequest(http.MethodGet, "/", nil)
	w = httptest.NewRecorder()
	s.handleViolationSnapshot(w, unauth, violationID)
	if w.Code != 403 {
		t.Fatalf("snapshot without claims: %d", w.Code)
	}

	// Other tenant must not fetch this otherwise valid violation snapshot.
	other := httptest.NewRequest(http.MethodGet, "/", nil)
	other = other.WithContext(context.WithValue(other.Context(), "user_claims", &UserClaims{Role: "factory_operator", SiteIDs: []string{"22222222-2222-2222-2222-222222222222"}}))
	w = httptest.NewRecorder()
	s.handleViolationSnapshot(w, other, violationID)
	if w.Code != 404 {
		t.Fatalf("cross-site snapshot leaked: %d", w.Code)
	}
	outside := filepath.Join(root, "outside.jpg")
	os.WriteFile(outside, imageBytes, 0600)
	os.Symlink(outside, filepath.Join(root, site, "escape.jpg"))
	for _, bad := range []string{"../outside.jpg", outside, site + "/../outside.jpg", site + "/escape.jpg", "22222222-2222-2222-2222-222222222222/test.jpg"} {
		err = s.withSiteTx(context.Background(), site, func(tx *sql.Tx) error {
			_, e := tx.Exec(`UPDATE violations SET snapshot_path=$1 WHERE id=$2`, bad, violationID)
			return e
		})
		if err != nil {
			t.Fatal(err)
		}
		w = httptest.NewRecorder()
		s.handleViolationSnapshot(w, r, violationID)
		if w.Code != 404 {
			t.Fatalf("unsafe snapshot accepted: %q %d", bad, w.Code)
		}
	}
	s.withSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		_, e := tx.Exec(`UPDATE violations SET snapshot_path=$1 WHERE id=$2`, site+"/test.jpg", violationID)
		return e
	})

	// Clip: served from the same folder as the snapshot (.mp4), only to the owning tenant.
	clipBytes := []byte("not-a-real-mp4-but-served-verbatim")
	w = httptest.NewRecorder()
	s.handleViolationClip(w, r, violationID)
	if w.Code != 404 {
		t.Fatalf("clip before it exists should be 404, got %d", w.Code)
	}
	if err := os.WriteFile(filepath.Join(filepath.Dir(filePath), "test.mp4"), clipBytes, 0600); err != nil {
		t.Fatal(err)
	}
	w = httptest.NewRecorder()
	s.handleViolationClip(w, r, violationID)
	if w.Code != 200 || !bytes.Equal(w.Body.Bytes(), clipBytes) || w.Header().Get("Content-Type") != "video/mp4" {
		t.Fatalf("clip: %d %q", w.Code, w.Header().Get("Content-Type"))
	}
	w = httptest.NewRecorder()
	s.handleViolationClip(w, other, violationID)
	if w.Code != 404 {
		t.Fatalf("cross-site clip leaked: %d", w.Code)
	}
	w = httptest.NewRecorder()
	s.handleViolationClip(w, unauth, violationID)
	if w.Code != 403 {
		t.Fatalf("clip without claims: %d", w.Code)
	}

	// Explicit downloads are sent as attachments and audited; plain viewing is not.
	var before int
	lastTestDB.QueryRow(`SELECT count(*) FROM audit_logs WHERE action='VIOLATION_EVIDENCE_DOWNLOAD'`).Scan(&before)
	rd := r.Clone(r.Context())
	rd.URL.RawQuery = "download=1"
	w = httptest.NewRecorder()
	s.handleViolationClip(w, rd, violationID)
	if w.Code != 200 || !strings.Contains(w.Header().Get("Content-Disposition"), "attachment") || !strings.HasSuffix(strings.TrimSuffix(w.Header().Get("Content-Disposition"), `"`), "-clip.mp4") {
		t.Fatalf("clip download headers: %d %q", w.Code, w.Header().Get("Content-Disposition"))
	}
	w = httptest.NewRecorder()
	s.handleViolationSnapshot(w, rd, violationID)
	if w.Code != 200 || !strings.HasSuffix(strings.TrimSuffix(w.Header().Get("Content-Disposition"), `"`), "-snapshot.jpg") {
		t.Fatalf("snapshot download headers: %d %q", w.Code, w.Header().Get("Content-Disposition"))
	}
	w = httptest.NewRecorder()
	s.handleViolationClip(w, r, violationID)
	if w.Header().Get("Content-Disposition") != "" {
		t.Fatal("plain view must not be an attachment")
	}
	var after int
	lastTestDB.QueryRow(`SELECT count(*) FROM audit_logs WHERE action='VIOLATION_EVIDENCE_DOWNLOAD'`).Scan(&after)
	if after-before != 2 {
		t.Fatalf("expected 2 audit rows for 2 downloads, got %d", after-before)
	}

	// A stale transition fails and must not undo the resolved state.
	w = httptest.NewRecorder()
	s.transitionViolation(w, request("/", `{}`), violationID, "ACKNOWLEDGED")
	if w.Code != 409 {
		t.Fatalf("expected conflict, got %d %s", w.Code, w.Body.String())
	}
	// Capture the real handler response and exports for the optional widget evidence run.
	if dir := os.Getenv("SHAWAF_EVIDENCE_DIR"); dir != "" {
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		r := request("/api/v1/analytics/dashboard?site_id="+site+"&range=7D", "")
		r.Method = http.MethodGet
		w = httptest.NewRecorder()
		s.handleAnalyticsDashboard(w, r)
		if w.Code != 200 {
			t.Fatal(w.Body.String())
		}
		if err := os.WriteFile(filepath.Join(dir, "analytics.json"), w.Body.Bytes(), 0600); err != nil {
			t.Fatal(err)
		}
		for _, format := range []string{"csv", "xlsx"} {
			r = request("/api/v1/reports/export?site_id="+site+"&format="+format, "")
			r.Method = http.MethodGet
			w = httptest.NewRecorder()
			s.handleReportsExport(w, r)
			if w.Code != 200 || w.Body.Len() == 0 {
				t.Fatalf("export failed: %d", w.Code)
			}
			if err := os.WriteFile(filepath.Join(dir, "violations."+format), w.Body.Bytes(), 0600); err != nil {
				t.Fatal(err)
			}
		}
	}

}
