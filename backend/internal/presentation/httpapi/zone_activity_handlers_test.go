package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type fakeZoneStore struct {
	got      []ports.ZoneInterval
	camera   string
	zone     string
	notFound bool
	rows     []ports.ZoneActivitySummary
	hourly   []ports.ZoneHourly
}

func (f *fakeZoneStore) RecordZoneActivity(_ context.Context, _, cam, zone string, in []ports.ZoneInterval) error {
	if f.notFound {
		return ports.ErrNotFound
	}
	f.got, f.camera, f.zone = in, cam, zone
	return nil
}
func (f *fakeZoneStore) ZoneActivityHourly(context.Context, string, time.Time, time.Time) ([]ports.ZoneHourly, string, error) {
	return f.hourly, "Africa/Cairo", nil
}
func (f *fakeZoneStore) ZoneSpans(context.Context, string, time.Time, time.Time) (ports.ZoneSpanSet, error) {
	return ports.ZoneSpanSet{}, nil
}
func (f *fakeZoneStore) ZoneActivity(context.Context, string, time.Time, time.Time) ([]ports.ZoneActivitySummary, error) {
	return f.rows, nil
}

func zoneServer(store *fakeZoneStore) *Server {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.zoneActivity = store
	return s
}

func TestEdgeZoneActivityStoresValidIntervalsAndRejectsBadOnes(t *testing.T) {
	store := &fakeZoneStore{}
	s := zoneServer(store)
	now := float64(time.Now().Unix())
	body := func(iv string) *strings.Reader {
		return strings.NewReader(`{"site_id":"11111111-1111-4111-8111-111111111111","camera_id":"cam","zone_id":"z1","intervals":[` + iv + `]}`)
	}
	ok := `{"interval_id":"22222222-2222-4222-8222-222222222222","started_at":` + ftoa(now-60) + `,"ended_at":` + ftoa(now-10) + `,"peak_people":2,"person_seconds":70,"visits":3,"open":false}`
	rec := httptest.NewRecorder()
	s.handleEdgeZoneActivity(rec, httptest.NewRequest(http.MethodPost, "/", body(ok)))
	if rec.Code != 200 || len(store.got) != 1 || store.got[0].PeakPeople != 2 || !store.got[0].Closed || store.camera != "cam" {
		t.Fatalf("valid report not stored: %d %s %+v", rec.Code, rec.Body.String(), store.got)
	}
	bad := []string{
		`{"interval_id":"not-a-uuid","started_at":1,"ended_at":2}`,
		`{"interval_id":"22222222-2222-4222-8222-222222222222","started_at":` + ftoa(now) + `,"ended_at":` + ftoa(now-5) + `}`,
		`{"interval_id":"22222222-2222-4222-8222-222222222222","started_at":` + ftoa(now-9e5) + `,"ended_at":` + ftoa(now) + `}`,
		`{"interval_id":"22222222-2222-4222-8222-222222222222","started_at":` + ftoa(now-9) + `,"ended_at":` + ftoa(now+9e4) + `}`,
		`{"interval_id":"22222222-2222-4222-8222-222222222222","started_at":` + ftoa(now-9) + `,"ended_at":` + ftoa(now-1) + `,"peak_people":-1}`,
	}
	for i, b := range bad {
		rec = httptest.NewRecorder()
		s.handleEdgeZoneActivity(rec, httptest.NewRequest(http.MethodPost, "/", body(b)))
		if rec.Code != 400 {
			t.Fatalf("bad interval %d accepted: %d", i, rec.Code)
		}
	}
	rec = httptest.NewRecorder()
	s.handleEdgeZoneActivity(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"site_id":"x"}`)))
	if rec.Code != 400 {
		t.Fatalf("bad site accepted: %d", rec.Code)
	}
	store.notFound = true
	rec = httptest.NewRecorder()
	s.handleEdgeZoneActivity(rec, httptest.NewRequest(http.MethodPost, "/", body(ok)))
	if rec.Code != 404 {
		t.Fatalf("unknown zone must be 404, got %d", rec.Code)
	}
}

func ftoa(f float64) string { b, _ := json.Marshal(f); return string(b) }

func TestZoneActivitySummaryComputesPercentAndAverageFromStoredData(t *testing.T) {
	last := time.Now()
	store := &fakeZoneStore{rows: []ports.ZoneActivitySummary{
		{ZoneID: "z1", ZoneName: "Press line", CameraID: "c", OccupiedSeconds: 600, PersonSeconds: 900, Visits: 3, PeakPeople: 2, LastActive: &last},
		{ZoneID: "z2", ZoneName: "Packing", CameraID: "c"},
	}}
	s := zoneServer(store)
	rec := httptest.NewRecorder()
	s.handleZoneActivity(rec, httptest.NewRequest(http.MethodGet, "/?window=24h", nil), "site")
	var out struct {
		Zones []map[string]interface{} `json:"zones"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil || len(out.Zones) != 2 {
		t.Fatalf("bad body: %v %s", err, rec.Body.String())
	}
	z := out.Zones[0]
	if z["occupancy_pct"].(float64) != 0.7 || z["avg_dwell_seconds"].(float64) != 300 || z["visits"].(float64) != 3 {
		t.Fatalf("wrong numbers: %+v", z)
	}
	if out.Zones[1]["visits"].(float64) != 0 || out.Zones[1]["last_active"] != nil {
		t.Fatalf("a never-used zone must show zeros and no last activity: %+v", out.Zones[1])
	}
	rec = httptest.NewRecorder()
	s.handleZoneActivity(rec, httptest.NewRequest(http.MethodGet, "/?window=bogus", nil), "site")
	if rec.Code != 400 {
		t.Fatalf("bogus window accepted")
	}
}

func TestZoneHourlyBuildsTwentyFourBucketsFromStoredRows(t *testing.T) {
	store := &fakeZoneStore{hourly: []ports.ZoneHourly{
		{ZoneID: "a", ZoneName: "Press", Hour: 9, OccupiedSeconds: 1800, Visits: 4},
		{ZoneID: "b", ZoneName: "Pack", Hour: 9, OccupiedSeconds: 600, Visits: 1},
		{ZoneID: "b", ZoneName: "Pack", Hour: 14, OccupiedSeconds: 60, Visits: 1},
		{ZoneID: "b", ZoneName: "Pack", Hour: 99, OccupiedSeconds: 60},
	}}
	s := zoneServer(store)
	rec := httptest.NewRecorder()
	s.handleZoneHourly(rec, httptest.NewRequest(http.MethodGet, "/?days=3", nil), "site")
	var out struct {
		Timezone string                   `json:"timezone"`
		Hours    []map[string]interface{} `json:"hours"`
		Zones    []map[string]interface{} `json:"zones"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil || len(out.Hours) != 24 || len(out.Zones) != 2 {
		t.Fatalf("bad body %v %s", err, rec.Body.String())
	}
	if out.Hours[9]["occupied_minutes"].(float64) != 40 || out.Hours[9]["visits"].(float64) != 5 || out.Hours[3]["occupied_minutes"].(float64) != 0 {
		t.Fatalf("wrong hours: %+v", out.Hours[9])
	}
	rec = httptest.NewRecorder()
	s.handleZoneHourly(rec, httptest.NewRequest(http.MethodGet, "/?days=0", nil), "site")
	if rec.Code != 400 {
		t.Fatal("days=0 accepted")
	}
}

func TestParseClockAndShiftInputRules(t *testing.T) {
	for in, want := range map[string]int{"00:00": 0, "08:30": 510, "23:59": 1439} {
		if got, ok := parseClock(in); !ok || got != want {
			t.Fatalf("%s -> %d %v", in, got, ok)
		}
	}
	for _, bad := range []string{"", "8:30", "24:00", "12:60", "ab:cd", "12-30", "12:300"} {
		if _, ok := parseClock(bad); ok {
			t.Fatalf("%q accepted", bad)
		}
	}
	if clock(1320) != "22:00" {
		t.Fatal("clock format")
	}
}
