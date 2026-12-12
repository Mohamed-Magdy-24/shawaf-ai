package httpapi

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Unknown-alert evidence follows the violation convention: only the
// persisted path inside the site's evidence folder is served.
func TestUnknownAlertEvidenceServing(t *testing.T) {
	s, f := rolesServer(t)
	s.evidenceDir = t.TempDir()
	siteDir := filepath.Join(s.evidenceDir, personSiteA)
	if err := os.MkdirAll(siteDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(siteDir, "alert.jpg"), []byte("jpeg-bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(siteDir, "alert.mp4"), []byte("mp4-bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	alertID := uuid.NewString()
	f.alerts[alertID] = &ports.UnknownAlert{
		ID: alertID, SiteID: personSiteA, Status: ports.AlertPending,
		SnapshotPath: personSiteA + "/alert.jpg",
		ClipPath:     personSiteA + "/alert.mp4",
	}
	base := "/api/v1/sites/" + personSiteA + "/unknown-alerts/" + alertID

	rec := rolesRequest(s, adminRequest(t, http.MethodGet, base+"/snapshot", nil), base+"/snapshot")
	if rec.Code != http.StatusOK || rec.Body.String() != "jpeg-bytes" {
		t.Fatalf("snapshot: want 200 jpeg-bytes, got %d %q", rec.Code, rec.Body.String())
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodGet, base+"/clip", nil), base+"/clip")
	if rec.Code != http.StatusOK || rec.Body.String() != "mp4-bytes" {
		t.Fatalf("clip: want 200 mp4-bytes, got %d %q", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "video/mp4" {
		t.Fatalf("clip content type: want video/mp4, got %q", ct)
	}

	// Unknown alert and a path escaping the site folder are the same 404.
	missing := "/api/v1/sites/" + personSiteA + "/unknown-alerts/" + uuid.NewString() + "/snapshot"
	rec = rolesRequest(s, adminRequest(t, http.MethodGet, missing, nil), missing)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("missing alert: want 404, got %d", rec.Code)
	}
	f.alerts[alertID].SnapshotPath = "../outside.jpg"
	rec = rolesRequest(s, adminRequest(t, http.MethodGet, base+"/snapshot", nil), base+"/snapshot")
	if rec.Code != http.StatusNotFound {
		t.Fatalf("escaping path: want 404, got %d", rec.Code)
	}
	f.alerts[alertID].SnapshotPath = ""
	rec = rolesRequest(s, adminRequest(t, http.MethodGet, base+"/snapshot", nil), base+"/snapshot")
	if rec.Code != http.StatusNotFound {
		t.Fatalf("empty path: want 404, got %d", rec.Code)
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodPost, base+"/snapshot", nil), base+"/snapshot")
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("POST snapshot: want 405, got %d", rec.Code)
	}
}

// The violation JSON carries the role-rule snapshot when the record has
// one, and omits it entirely on legacy rows.
func TestViolationJSONRoleSnapshot(t *testing.T) {
	visitID := uuid.NewString()
	raw, err := json.Marshal(violationFromRecord(ports.ViolationRecord{
		ID: uuid.NewString(), RoleName: "Worker", RuleCode: "zone_access_denied",
		IdentityStatus: "identified", VisitID: &visitID,
	}))
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`"role_name":"Worker"`, `"rule_code":"zone_access_denied"`,
		`"identity_status":"identified"`, `"visit_id":"` + visitID + `"`} {
		if !strings.Contains(string(raw), want) {
			t.Fatalf("violation JSON missing %s: %s", want, raw)
		}
	}
	raw, err = json.Marshal(violationFromRecord(ports.ViolationRecord{ID: uuid.NewString()}))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "role_name") || strings.Contains(string(raw), "visit_id") {
		t.Fatalf("legacy violation JSON must omit the snapshot: %s", raw)
	}
}
