package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/safety"
)

type fakeSafety struct {
	on       map[string]bool
	signals  []ports.SafetySignal
	reviewed string
	miss     bool
}

func (f *fakeSafety) EnabledRules(context.Context, string) (map[string]bool, error) { return f.on, nil }
func (f *fakeSafety) SetRule(_ context.Context, _, rule string, e bool) error {
	f.on[rule] = e
	return nil
}
func (f *fakeSafety) RecordSignal(_ context.Context, _ string, s ports.SafetySignal) error {
	if f.miss {
		return ports.ErrNotFound
	}
	f.signals = append(f.signals, s)
	return nil
}
func (f *fakeSafety) ListSignals(context.Context, string, string, int) ([]ports.SafetySignal, error) {
	return f.signals, nil
}
func (f *fakeSafety) ReviewSignal(_ context.Context, _, id, st, _ string) error {
	if f.miss {
		return ports.ErrNotFound
	}
	f.reviewed = id + ":" + st
	return nil
}

const sid = "11111111-1111-4111-8111-111111111111"

func TestEdgeSafetySignalOnlyStoresEnabledLiveKnownRules(t *testing.T) {
	f := &fakeSafety{on: map[string]bool{}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.safety = f
	post := func(body string) (int, string) {
		rec := httptest.NewRecorder()
		s.handleEdgeSafetySignal(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
		return rec.Code, rec.Body.String()
	}
	good := `{"site_id":"` + sid + `","camera_id":"c","kind":"fall","occurred_at_ms":` + itoa(time.Now().UnixMilli()) + `}`
	if c, b := post(good); c != 200 || !strings.Contains(b, `"stored":false`) || len(f.signals) != 0 {
		t.Fatalf("a switched-off rule must store nothing: %d %s", c, b)
	}
	f.on["fall"] = true
	if c, b := post(good); c != 200 || !strings.Contains(b, `"stored":true`) || len(f.signals) != 1 {
		t.Fatalf("enabled rule not stored: %d %s", c, b)
	}
	for _, bad := range []string{
		`{"site_id":"` + sid + `","camera_id":"c","kind":"fire_smoke"}`, // no detector exists: refuse
		`{"site_id":"` + sid + `","camera_id":"c","kind":"nonsense"}`,
		`{"site_id":"bad","camera_id":"c","kind":"fall"}`,
		`{"site_id":"` + sid + `","camera_id":"","kind":"fall"}`, `x`,
	} {
		if c, _ := post(bad); c != 400 {
			t.Fatalf("bad payload accepted (%d): %s", c, bad)
		}
	}
	f.miss = true
	if c, _ := post(good); c != 404 {
		t.Fatalf("unknown camera must be 404, got %d", c)
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func TestSafetyRulesCatalogueAndSwitching(t *testing.T) {
	f := &fakeSafety{on: map[string]bool{}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.safety = f
	rec := httptest.NewRecorder()
	s.handleSafety(rec, httptest.NewRequest(http.MethodGet, "/", nil), sid, []string{"rules"})
	body := rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, `"key":"fall"`) || !strings.Contains(body, `"status":"needs_model"`) || strings.Contains(body, `"enabled":true`) {
		t.Fatalf("catalogue wrong: %d %s", rec.Code, body)
	}
	// PUT needs an admin: no claims on this request, so it is refused
	rec = httptest.NewRecorder()
	s.handleSafety(rec, httptest.NewRequest(http.MethodPut, "/", strings.NewReader(`{"enabled":true}`)), sid, []string{"rules", "fall"})
	if rec.Code != http.StatusForbidden || f.on["fall"] {
		t.Fatalf("non-admin switched a rule: %d", rec.Code)
	}
	// review needs a valid id and status
	for _, c := range []struct{ id, body string }{{"nope", `{"status":"confirmed"}`}, {sid, `{"status":"deleted"}`}} {
		rec = httptest.NewRecorder()
		s.handleSafety(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(c.body)), sid, []string{"signals", c.id, "review"})
		if rec.Code != 400 {
			t.Fatalf("bad review accepted: %d", rec.Code)
		}
	}
	rec = httptest.NewRecorder()
	s.handleSafety(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"status":"confirmed"}`)), sid, []string{"signals", sid, "review"})
	if rec.Code != 200 || f.reviewed != sid+":confirmed" {
		t.Fatalf("review failed: %d %s", rec.Code, f.reviewed)
	}
	rec = httptest.NewRecorder()
	s.handleSafety(rec, httptest.NewRequest(http.MethodGet, "/?status=weird", nil), sid, []string{"signals"})
	if rec.Code != 400 {
		t.Fatalf("bad status filter accepted")
	}
}

func TestEdgeSafetyRulesListsOnlyLiveEnabled(t *testing.T) {
	f := &fakeSafety{on: map[string]bool{"fall": true, "fire_smoke": true}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.safety = f
	rec := httptest.NewRecorder()
	s.handleEdgeSafetyRules(rec, httptest.NewRequest(http.MethodGet, "/?site_id="+sid, nil))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"fall"`) || strings.Contains(rec.Body.String(), "fire_smoke") {
		t.Fatalf("worker must only be told live rules: %s", rec.Body.String())
	}
}

func TestCatalogueMatchesTheWorkerRules(t *testing.T) {
	src, err := os.ReadFile("../../../../ai-workers/worker/safety_rules.py")
	if err != nil {
		t.Skip("worker source not available")
	}
	for _, r := range safety.Rules {
		if !strings.Contains(string(src), `"`+r.Key+`": {"title": "`+r.Title+`", "status": "`+r.Status+`"`) {
			t.Fatalf("rule %s differs between Go and the worker", r.Key)
		}
	}
}

func TestWorkerCapabilitiesUnlockModelRulesOnlyWhileFresh(t *testing.T) {
	f := &fakeSafety{on: map[string]bool{"ppe_zone": true}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.safety = f
	rules := func() string {
		rec := httptest.NewRecorder()
		s.handleEdgeSafetyRules(rec, httptest.NewRequest(http.MethodGet, "/?site_id="+sid, nil))
		return rec.Body.String()
	}
	if strings.Contains(rules(), "ppe_zone") {
		t.Fatal("model rule offered with no model")
	}
	post := func(body string) int {
		rec := httptest.NewRecorder()
		s.handleEdgeSafetyCapabilities(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
		return rec.Code
	}
	if post(`{"site_id":"bad","rules":["ppe_zone"]}`) != 400 || post(`x`) != 400 {
		t.Fatal("bad capability report accepted")
	}
	if post(`{"site_id":"`+sid+`","rules":["ppe_zone","fall","nonsense"]}`) != 200 {
		t.Fatal("good report refused")
	}
	if !strings.Contains(rules(), "ppe_zone") {
		t.Fatal("installed model not offered")
	}
	rec := httptest.NewRecorder()
	s.handleSafety(rec, httptest.NewRequest(http.MethodGet, "/", nil), sid, []string{"rules"})
	if !strings.Contains(rec.Body.String(), `"status":"pretrained"`) {
		t.Fatalf("status not updated: %s", rec.Body.String())
	}
	// a rule with no model on this worker stays refused
	rec = httptest.NewRecorder()
	s.handleEdgeSafetySignal(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"site_id":"`+sid+`","camera_id":"c","kind":"fire_smoke"}`)))
	if rec.Code != 400 {
		t.Fatalf("fire_smoke accepted without a model: %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleEdgeSafetySignal(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"site_id":"`+sid+`","camera_id":"c","kind":"ppe_zone"}`)))
	if rec.Code != 200 || len(f.signals) != 1 {
		t.Fatalf("ppe signal refused: %d", rec.Code)
	}
}
