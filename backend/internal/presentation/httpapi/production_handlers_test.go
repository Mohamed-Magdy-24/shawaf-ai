package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type fakeProduction struct {
	rows     []ports.ProductionCounts
	recorded *ports.ProductionCounts
}

func (f *fakeProduction) RecordProductionSnapshot(_ context.Context, _ string, c ports.ProductionCounts) error {
	f.recorded = &c
	return nil
}

func (f *fakeProduction) ProductionSnapshots(context.Context, string, time.Time, time.Time) ([]ports.ProductionCounts, string, error) {
	return f.rows, "Africa/Cairo", nil
}

const prodSite = "11111111-1111-4111-8111-111111111111"

func TestProductionSummaryReconcilesStoredWindows(t *testing.T) {
	f := &fakeProduction{rows: []ports.ProductionCounts{
		{RawCakes: 500, RawRejects: 10, Bags: 470, PackingRejects: 20, CartonsSealed: 12, SKUMix: map[string]int{"Beef": 12}},
		{RawCakes: 500, RawRejects: 10, Bags: 490, PackingRejects: 0, CartonsSealed: 12, SKUMix: map[string]int{"Beef": 12}},
	}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = f
	rec := httptest.NewRecorder()
	s.handleProductionSummary(rec, httptest.NewRequest(http.MethodGet, "/?days=1", nil), prodSite)
	body := rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, `"available":true`) || !strings.Contains(body, `"ok":true`) ||
		!strings.Contains(body, `"raw_cakes":1000`) || !strings.Contains(body, `"waste_total":40`) ||
		!strings.Contains(body, `"timezone":"Africa/Cairo"`) || !strings.Contains(body, `"windows":2`) {
		t.Fatalf("summary wrong: %d %s", rec.Code, body)
	}
}

func TestProductionSummarySurfacesIntegrityAlerts(t *testing.T) {
	// 24 Beef cartons expect 960 bags; packing counted 900. The summary
	// must carry ok:false and the worker's alert code, not clean figures.
	f := &fakeProduction{rows: []ports.ProductionCounts{
		{RawCakes: 1000, RawRejects: 20, Bags: 900, PackingRejects: 20, CartonsSealed: 24, SKUMix: map[string]int{"Beef": 24}},
	}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = f
	rec := httptest.NewRecorder()
	s.handleProductionSummary(rec, httptest.NewRequest(http.MethodGet, "/", nil), prodSite)
	body := rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, `"ok":false`) || !strings.Contains(body, `"bags_carton_mismatch"`) {
		t.Fatalf("mismatch must surface as an alert: %d %s", rec.Code, body)
	}
}

func TestProductionSummaryNoDataIsAvailableFalse(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = &fakeProduction{}
	rec := httptest.NewRecorder()
	s.handleProductionSummary(rec, httptest.NewRequest(http.MethodGet, "/", nil), prodSite)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"available":false`) {
		t.Fatalf("no windows must be available:false, got %d %s", rec.Code, rec.Body.String())
	}
	// And with no store wired at all.
	s2 := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	rec = httptest.NewRecorder()
	s2.handleProductionSummary(rec, httptest.NewRequest(http.MethodGet, "/", nil), prodSite)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"available":false`) {
		t.Fatalf("no store must be available:false, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestProductionSummaryWindowValidation(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = &fakeProduction{}
	for _, q := range []string{"/?days=0", "/?days=91", "/?days=x", "/?from=2026-01-01T00:00:00Z", "/?from=bad&to=2026-01-02T00:00:00Z", "/?from=2026-01-02T00:00:00Z&to=2026-01-01T00:00:00Z"} {
		rec := httptest.NewRecorder()
		s.handleProductionSummary(rec, httptest.NewRequest(http.MethodGet, q, nil), prodSite)
		if rec.Code != 400 {
			t.Fatalf("%s must be 400, got %d", q, rec.Code)
		}
	}
	rec := httptest.NewRecorder()
	s.handleProductionSummary(rec, httptest.NewRequest(http.MethodGet, "/?from=2026-01-01T00:00:00Z&to=2026-01-02T00:00:00Z", nil), prodSite)
	if rec.Code != 200 {
		t.Fatalf("explicit window must be accepted, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleProductionSummary(rec, httptest.NewRequest(http.MethodPost, "/", nil), prodSite)
	if rec.Code != 405 {
		t.Fatalf("POST to the summary must be 405, got %d", rec.Code)
	}
}

func TestProductionSummaryRootRequiresAuthorizedSite(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = &fakeProduction{}
	withClaims := func(role string, sites []string) *http.Request {
		r := httptest.NewRequest(http.MethodGet, "/?site_id="+prodSite, nil)
		return r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: role, SiteIDs: sites}))
	}
	rec := httptest.NewRecorder()
	s.handleProductionSummaryRoot(rec, httptest.NewRequest(http.MethodGet, "/", nil))
	if rec.Code != 400 {
		t.Fatalf("missing site_id must be 400, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleProductionSummaryRoot(rec, withClaims("operator", []string{"22222222-2222-4222-8222-222222222222"}))
	if rec.Code != 403 {
		t.Fatalf("operator of another site must be 403, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleProductionSummaryRoot(rec, withClaims("operator", []string{prodSite}))
	if rec.Code != 200 {
		t.Fatalf("authorized operator must be 200, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleProductionSummaryRoot(rec, withClaims("admin", nil))
	if rec.Code != 200 {
		t.Fatalf("admin must be 200, got %d", rec.Code)
	}
}

func TestEdgeProductionSnapshotIngestionIsAudited(t *testing.T) {
	// Ingestion replaces the stored window under a shared worker token, so
	// the audit entry is the only record that a (re-)report happened.
	f := &fakeProduction{}
	audit := &fakeAuditStore{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = f
	s.audit = audit
	body := `{"site_id":"` + prodSite + `","window_start":"2026-12-07T06:00:00Z","window_end":"2026-12-07T07:00:00Z","raw_cakes":1000,"raw_rejects":20,"bags":960,"packing_rejects":20,"cartons_sealed":24,"sku_mix":{"Beef":24}}`
	rec := httptest.NewRecorder()
	s.handleEdgeProductionSnapshot(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
	if rec.Code != 200 || f.recorded == nil {
		t.Fatalf("valid snapshot must be stored, got %d %s", rec.Code, rec.Body.String())
	}
	if len(audit.entries) != 1 {
		t.Fatalf("exactly one audit entry must be written, got %d", len(audit.entries))
	}
	e := audit.entries[0]
	if e.Action != "PRODUCTION_SNAPSHOT_INGESTED" || e.SiteID == nil || *e.SiteID != prodSite {
		t.Fatalf("audit entry must name the action and site: %+v", e)
	}
	if !strings.Contains(string(e.DetailsJSON), `"window_start":"2026-12-07T06:00:00Z"`) ||
		!strings.Contains(string(e.DetailsJSON), `"cartons_sealed":24`) {
		t.Fatalf("audit entry must carry the window and counts: %s", e.DetailsJSON)
	}
}

func TestEdgeProductionSnapshotValidates(t *testing.T) {
	f := &fakeProduction{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.production = f
	post := func(body string) int {
		rec := httptest.NewRecorder()
		s.handleEdgeProductionSnapshot(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
		return rec.Code
	}
	win := `"window_start":"2026-12-07T06:00:00Z","window_end":"2026-12-07T07:00:00Z"`
	good := `{"site_id":"` + prodSite + `",` + win + `,"raw_cakes":1000,"raw_rejects":20,"bags":960,"packing_rejects":20,"cartons_sealed":24,"sku_mix":{"Beef":24}}`
	if c := post(good); c != 200 || f.recorded == nil || f.recorded.Bags != 960 || f.recorded.SKUMix["Beef"] != 24 {
		t.Fatalf("valid snapshot refused: %d", c)
	}
	for _, bad := range []string{
		`{"site_id":"x",` + win + `,"raw_cakes":1}`,
		`{"site_id":"` + prodSite + `","window_start":"2026-12-07T07:00:00Z","window_end":"2026-12-07T06:00:00Z","raw_cakes":1}`,
		`{"site_id":"` + prodSite + `",` + win + `,"raw_cakes":-1}`,
		`{"site_id":"` + prodSite + `",` + win + `,"raw_cakes":10000001}`,
		`{"site_id":"` + prodSite + `",` + win + `,"sku_mix":{"Beef":-1}}`,
		`{"site_id":"` + prodSite + `",` + win + `,"bags_per_carton":{"Beef":0}}`,
		`{"site_id":"` + prodSite + `",` + win + `,"surprise":1}`,
		`nope`,
	} {
		if c := post(bad); c != 400 {
			t.Fatalf("bad payload accepted (%d): %s", c, bad)
		}
	}
	s2 := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	rec := httptest.NewRecorder()
	s2.handleEdgeProductionSnapshot(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(good)))
	if rec.Code != 503 {
		t.Fatalf("no store must be 503, got %d", rec.Code)
	}
}
