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

type fakeHeat struct {
	got   []ports.HeatCell
	cells []ports.HeatCell
	miss  bool
}

func (f *fakeHeat) RecordHeat(_ context.Context, _, _ string, _ time.Time, c []ports.HeatCell) error {
	if f.miss {
		return ports.ErrNotFound
	}
	f.got = c
	return nil
}
func (f *fakeHeat) Heatmap(context.Context, string, string, time.Time, time.Time) ([]ports.HeatCell, error) {
	return f.cells, nil
}

func TestEdgeHeatmapValidatesGridAndCells(t *testing.T) {
	f := &fakeHeat{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.heatmaps = f
	post := func(body string) int {
		rec := httptest.NewRecorder()
		s.handleEdgeHeatmap(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body)))
		return rec.Code
	}
	site := `"site_id":"11111111-1111-4111-8111-111111111111","camera_id":"c","grid_w":32,"grid_h":18`
	if c := post(`{` + site + `,"cells":[{"x":0,"y":0,"hits":3},{"x":31,"y":17,"hits":1}]}`); c != 200 || len(f.got) != 2 {
		t.Fatalf("valid refused: %d", c)
	}
	for _, bad := range []string{
		`{` + site + `,"cells":[{"x":32,"y":0,"hits":1}]}`,
		`{` + site + `,"cells":[{"x":0,"y":18,"hits":1}]}`,
		`{` + site + `,"cells":[{"x":0,"y":0,"hits":0}]}`,
		`{` + site + `,"cells":[{"x":0,"y":0,"hits":99999999}]}`,
		`{` + site + `,"cells":[]}`,
		`{"site_id":"x","camera_id":"c","grid_w":32,"grid_h":18,"cells":[{"x":0,"y":0,"hits":1}]}`,
		`{"site_id":"11111111-1111-4111-8111-111111111111","camera_id":"c","grid_w":64,"grid_h":18,"cells":[{"x":0,"y":0,"hits":1}]}`,
	} {
		if c := post(bad); c != 400 {
			t.Fatalf("bad payload accepted (%d): %s", c, bad)
		}
	}
	f.miss = true
	if c := post(`{` + site + `,"cells":[{"x":0,"y":0,"hits":1}]}`); c != 404 {
		t.Fatalf("unknown camera must be 404, got %d", c)
	}
}

func TestCameraHeatmapReturnsTotalsAndPeak(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.heatmaps = &fakeHeat{cells: []ports.HeatCell{{X: 1, Y: 2, Hits: 5}, {X: 3, Y: 4, Hits: 9}}}
	rec := httptest.NewRecorder()
	s.handleCameraHeatmap(rec, httptest.NewRequest(http.MethodGet, "/?days=3", nil), "site", "cam")
	var out map[string]interface{}
	_ = json.Unmarshal(rec.Body.Bytes(), &out)
	if out["total_hits"].(float64) != 14 || out["peak_hits"].(float64) != 9 || len(out["cells"].([]interface{})) != 2 {
		t.Fatalf("%v", out)
	}
	rec = httptest.NewRecorder()
	s.handleCameraHeatmap(rec, httptest.NewRequest(http.MethodGet, "/?days=500", nil), "site", "cam")
	if rec.Code != 400 {
		t.Fatal("days=500 accepted")
	}
}
