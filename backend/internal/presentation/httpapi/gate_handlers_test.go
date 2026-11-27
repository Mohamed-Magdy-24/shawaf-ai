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

type fakeGate struct {
	line    *ports.GateLine
	in, out int
	miss    bool
	buckets []ports.GateBucket
}

func (f *fakeGate) GateLine(context.Context, string, string) (ports.GateLine, error) {
	if f.line == nil {
		return ports.GateLine{}, ports.ErrNotFound
	}
	return *f.line, nil
}
func (f *fakeGate) SetGateLine(_ context.Context, _, _ string, l ports.GateLine) error {
	f.line = &l
	return nil
}
func (f *fakeGate) DeleteGateLine(context.Context, string, string) error { f.line = nil; return nil }
func (f *fakeGate) RecordGate(_ context.Context, _, _ string, _ time.Time, in, out int) error {
	if f.miss {
		return ports.ErrNotFound
	}
	f.in, f.out = in, out
	return nil
}
func (f *fakeGate) GateBuckets(context.Context, string, time.Time, time.Time) ([]ports.GateBucket, string, error) {
	return f.buckets, "UTC", nil
}

func TestEdgeGateCrossingsValidates(t *testing.T) {
	f := &fakeGate{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.gates = f
	post := func(body string) int {
		rec := httptest.NewRecorder()
		s.handleEdgeGateCrossings(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
		return rec.Code
	}
	site := `"site_id":"11111111-1111-4111-8111-111111111111","camera_id":"c"`
	if c := post(`{` + site + `,"in":3,"out":1}`); c != 200 || f.in != 3 || f.out != 1 {
		t.Fatalf("valid refused: %d", c)
	}
	for _, bad := range []string{`{` + site + `,"in":0,"out":0}`, `{` + site + `,"in":-1,"out":2}`, `{` + site + `,"in":99999,"out":0}`,
		`{"site_id":"x","camera_id":"c","in":1,"out":0}`, `{"site_id":"11111111-1111-4111-8111-111111111111","camera_id":"","in":1,"out":0}`, `nope`} {
		if c := post(bad); c != 400 {
			t.Fatalf("bad payload accepted (%d): %s", c, bad)
		}
	}
	f.miss = true
	if c := post(`{` + site + `,"in":1,"out":0}`); c != 404 {
		t.Fatalf("unknown camera must be 404, got %d", c)
	}
}

func TestValidGateLine(t *testing.T) {
	ok := ports.GateLine{X1: 0.1, Y1: 0.5, X2: 0.9, Y2: 0.5}
	if !validGateLine(ok) {
		t.Fatal("good line refused")
	}
	for _, bad := range []ports.GateLine{{X1: -0.1, Y1: 0, X2: 1, Y2: 1}, {X1: 0, Y1: 0, X2: 1.2, Y2: 1}, {X1: 0.5, Y1: 0.5, X2: 0.51, Y2: 0.5}} {
		if validGateLine(bad) {
			t.Fatalf("bad line accepted: %+v", bad)
		}
	}
}

func TestEdgeGateLineReturnsLineOrNull(t *testing.T) {
	f := &fakeGate{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.gates = f
	get := func(q string) (int, string) {
		rec := httptest.NewRecorder()
		s.handleEdgeGateLine(rec, httptest.NewRequest(http.MethodGet, "/?"+q, nil))
		return rec.Code, rec.Body.String()
	}
	site := "site_id=11111111-1111-4111-8111-111111111111&camera_id=c"
	if c, b := get(site); c != 200 || !strings.Contains(b, `"line":null`) {
		t.Fatalf("no line: %d %s", c, b)
	}
	f.line = &ports.GateLine{X1: 0.1, Y1: 0.2, X2: 0.8, Y2: 0.2}
	if c, b := get(site); c != 200 || !strings.Contains(b, "0.8") {
		t.Fatalf("line: %d %s", c, b)
	}
	if c, _ := get("site_id=bad&camera_id=c"); c != 400 {
		t.Fatalf("bad site must be 400, got %d", c)
	}
}

func TestGateCountsSumsPerCameraAndShift(t *testing.T) {
	now := time.Now().UTC()
	f := &fakeGate{buckets: []ports.GateBucket{{CameraID: "a", Start: now.Add(-time.Hour), In: 4, Out: 1}, {CameraID: "a", Start: now.Add(-30 * time.Minute), In: 1, Out: 0}, {CameraID: "b", Start: now.Add(-time.Hour), In: 2, Out: 2}}}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.gates = f
	rec := httptest.NewRecorder()
	s.handleGateCounts(rec, httptest.NewRequest(http.MethodGet, "/?days=2", nil), "11111111-1111-4111-8111-111111111111")
	body := rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, `"camera_id":"a"`) || !strings.Contains(body, `"in":5`) || !strings.Contains(body, `"out":2`) {
		t.Fatalf("counts wrong: %d %s", rec.Code, body)
	}
	rec = httptest.NewRecorder()
	s.handleGateCounts(rec, httptest.NewRequest(http.MethodGet, "/?days=0", nil), "x")
	if rec.Code != 400 {
		t.Fatalf("days=0 must be 400, got %d", rec.Code)
	}
}

func TestUnknownFieldsAndOddLabelsAreRejected(t *testing.T) {
	if validBatchID(strings.Repeat("a", 65)) || validBatchID("a b") || !validBatchID("") || !validBatchID("abc123") {
		t.Fatal("batch id validation wrong")
	}
	if plainLabel("<script>") || plainLabel("a\nb") || plainLabel("a&b") || !plainLabel("Day shift 1") {
		t.Fatal("label validation wrong")
	}
}

func TestValidKeepClearArea(t *testing.T) {
	ok := []ports.Point{{X: .1, Y: .1}, {X: .6, Y: .1}, {X: .6, Y: .5}}
	if !validArea(ok) {
		t.Fatal("a real triangle must be valid")
	}
	if validArea(ok[:2]) || validArea([]ports.Point{{X: 0, Y: 0}, {X: .5, Y: .5}, {X: 1, Y: 1}}) ||
		validArea([]ports.Point{{X: 0, Y: 0}, {X: 2, Y: 0}, {X: 1, Y: 1}}) || validArea(make([]ports.Point, 13)) {
		t.Fatal("too few corners, a flat line, out-of-picture and too many corners must be refused")
	}
}
