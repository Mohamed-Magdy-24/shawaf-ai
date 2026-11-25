package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestIdentitySettingsDefaultOffAdminOnlyAndPersisted(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	t.Setenv("WORKER_CONTROL_URL", "")
	db := getTestDB(t)
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-signing-key-not-a-user-credential")
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'idset','test','UTC')`, site, "I"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	call := func(method, role string, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/x", bytes.NewReader([]byte(body)))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "u-" + role, Role: role, SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		s.handleIdentitySettings(w, r, site)
		return w
	}
	var st identitySettings
	w := call("GET", "operator", "")
	if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &st) != nil || st.FaceMatching || st.CrossCameraLinking {
		t.Fatalf("a site with no row must read as both OFF: %d %s", w.Code, w.Body.String())
	}
	if w := call("PUT", "operator", `{"face_matching":true,"cross_camera_linking":true}`); w.Code != http.StatusForbidden {
		t.Fatalf("operator must not change switches: %d", w.Code)
	}
	if w := call("PUT", "admin", `{"face_matching":true}`); w.Code != http.StatusBadRequest {
		t.Fatalf("partial body must be refused: %d", w.Code)
	}
	if w := call("PUT", "admin", `{"face_matching":true,"cross_camera_linking":false}`); w.Code != http.StatusOK {
		t.Fatalf("admin save failed: %d %s", w.Code, w.Body.String())
	}
	w = call("GET", "operator", "")
	st = identitySettings{}
	_ = json.Unmarshal(w.Body.Bytes(), &st)
	if !st.FaceMatching || st.CrossCameraLinking || st.UpdatedBy != "u-admin" {
		t.Fatalf("saved state wrong: %+v", st)
	}
}
