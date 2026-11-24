package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestCameraEditDeleteRealDatabase(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	t.Setenv("WORKER_CONTROL_URL", "")
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'edit-delete-test','test','UTC')`, site, "T"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	do := func(method, body, role, id string, h func(http.ResponseWriter, *http.Request)) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/", strings.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: role, SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		h(w, r)
		return w
	}
	reg := do("POST", `{"camera_id":"c1","name":"first","rtsp_url":"rtsp://203.0.113.9:554/x?y=1","fps_target":4}`, "admin", "", func(w http.ResponseWriter, r *http.Request) { s.handleRegisterSiteCamera(w, r, site) })
	if reg.Code != 201 {
		t.Fatalf("register: %d %s", reg.Code, reg.Body.String())
	}
	item := func(method, body, role string) *httptest.ResponseRecorder {
		return do(method, body, role, "c1", func(w http.ResponseWriter, r *http.Request) { s.handleCameraItem(w, r, site, "c1") })
	}
	if w := item("PUT", `{"name":"renamed"}`, "operator"); w.Code != 403 {
		t.Fatalf("operator must not edit: %d", w.Code)
	}
	if w := item("PUT", `{"fps_target":99}`, "admin"); w.Code != 400 {
		t.Fatalf("bad fps accepted: %d", w.Code)
	}
	if w := item("PUT", `{"name":"renamed","fps_target":7}`, "admin"); w.Code != 200 {
		t.Fatalf("edit: %d %s", w.Code, w.Body.String())
	}
	cams, err := repo.GetCameras(context.Background(), site)
	if err != nil || len(cams) != 1 || cams[0].Name != "renamed" || cams[0].TargetFPS != 7 {
		t.Fatalf("edit not stored: %v %+v", err, cams)
	}
	if w := item("DELETE", ``, "operator"); w.Code != 403 {
		t.Fatalf("operator must not delete: %d", w.Code)
	}
	if w := item("DELETE", ``, "admin"); w.Code != 200 {
		t.Fatalf("delete: %d %s", w.Code, w.Body.String())
	}
	if w := item("DELETE", ``, "admin"); w.Code != 404 {
		t.Fatalf("second delete should be 404: %d", w.Code)
	}
	cams, _ = repo.GetCameras(context.Background(), site)
	if len(cams) != 0 {
		t.Fatal("camera still listed")
	}
}
