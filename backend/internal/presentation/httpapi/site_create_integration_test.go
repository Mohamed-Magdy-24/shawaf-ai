package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func siteRequest(method, body, role string) *http.Request {
	r := httptest.NewRequest(method, "/api/v1/sites", strings.NewReader(body))
	return r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: uuid.NewString(), Role: role}))
}

func TestCreateSiteIsAdminOnlyValidatedAndNeverSeeded(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-signing-key-not-a-user-credential")
	code := "T" + strings.ToUpper(strings.ReplaceAll(uuid.NewString()[:8], "-", ""))
	good := `{"name":"Plant ` + code + `","code":"` + code + `","timezone":"Africa/Cairo","location":"Gate 1"}`
	t.Cleanup(func() { db.Exec(`DELETE FROM sites WHERE upper(code)=upper($1)`, code) })

	w := httptest.NewRecorder()
	s.handleSites(w, siteRequest(http.MethodPost, good, "operator"))
	if w.Code != http.StatusForbidden {
		t.Fatalf("operator must not create sites, got %d", w.Code)
	}
	for name, body := range map[string]string{
		"empty name":    `{"name":" ","code":"A1","timezone":"UTC"}`,
		"bad code":      `{"name":"x","code":"a b;--","timezone":"UTC"}`,
		"long code":     `{"name":"x","code":"ABCDEFGHIJKLMNOPQRSTU","timezone":"UTC"}`,
		"bad timezone":  `{"name":"x","code":"A1","timezone":"Mars/Base"}`,
		"missing tz":    `{"name":"x","code":"A1"}`,
		"unknown field": `{"name":"x","code":"A1","timezone":"UTC","is_active":false}`,
		"not json":      `nope`,
	} {
		w = httptest.NewRecorder()
		s.handleSites(w, siteRequest(http.MethodPost, body, "admin"))
		if w.Code != http.StatusBadRequest {
			t.Errorf("%s: want 400 got %d %s", name, w.Code, w.Body.String())
		}
	}
	w = httptest.NewRecorder()
	s.handleSites(w, siteRequest(http.MethodPost, good, "admin"))
	if w.Code != http.StatusCreated {
		t.Fatalf("admin create failed: %d %s", w.Code, w.Body.String())
	}
	var created struct {
		Data struct {
			ID, Code, Timezone string
		} `json:"data"`
	}
	json.Unmarshal(w.Body.Bytes(), &created)
	if _, err := uuid.Parse(created.Data.ID); err != nil || created.Data.Code != code || created.Data.Timezone != "Africa/Cairo" {
		t.Fatalf("response must echo the entered values with a server-made id: %s", w.Body.String())
	}
	// Duplicate code is a clean 409 and never leaks database text.
	w = httptest.NewRecorder()
	s.handleSites(w, siteRequest(http.MethodPost, strings.Replace(good, code, strings.ToLower(code), 2), "admin"))
	if w.Code != http.StatusConflict || strings.Contains(strings.ToLower(w.Body.String()), "duplicate") || strings.Contains(w.Body.String(), "sites_code_unique") {
		t.Fatalf("duplicate: %d %s", w.Code, w.Body.String())
	}
	// Admin sees the new site; an operator with no assignment sees nothing.
	w = httptest.NewRecorder()
	s.handleSites(w, siteRequest(http.MethodGet, "", "admin"))
	if !strings.Contains(w.Body.String(), created.Data.ID) {
		t.Fatalf("admin list misses new site: %s", w.Body.String())
	}
	w = httptest.NewRecorder()
	s.handleSites(w, siteRequest(http.MethodGet, "", "operator"))
	if strings.Contains(w.Body.String(), created.Data.ID) {
		t.Fatalf("unassigned operator must not see the site")
	}
	w = httptest.NewRecorder()
	s.handleSites(w, siteRequest(http.MethodDelete, "", "admin"))
	if w.Code != http.StatusMethodNotAllowed {
		t.Fatalf("unsupported method: %d", w.Code)
	}
}
