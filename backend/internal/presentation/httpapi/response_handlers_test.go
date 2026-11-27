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

type fakeResp struct{ st ports.ResponseStats }

func (f fakeResp) ResponseStats(context.Context, string, time.Time, time.Time) (ports.ResponseStats, error) {
	return f.st, nil
}

type fakeShifts struct{}

func (fakeShifts) ListShifts(context.Context, string) ([]ports.Shift, error) {
	return []ports.Shift{{ID: "all", Name: "All day", StartMin: 0, EndMin: 0 + 1439}}, nil
}
func (fakeShifts) ReplaceShifts(context.Context, string, []ports.Shift) error { return nil }

func TestResponseStatsShapeAndValidation(t *testing.T) {
	now := time.Now().UTC()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.responseStats = fakeResp{ports.ResponseStats{Total: 5, Answered: 3, Unanswered: 2, Overdue: 1, MedianSec: 120.04, SlowestSec: 900, Timezone: "UTC",
		Hours:   []ports.HourCount{{Start: now.Add(-2 * time.Hour).Truncate(time.Hour), Count: 4}, {Start: now.Add(-time.Hour).Truncate(time.Hour), Count: 1}},
		Cameras: []ports.CameraCount{{CameraID: "c1", Count: 5}}}}
	s.shifts = fakeShifts{}
	rec := httptest.NewRecorder()
	s.handleResponseStats(rec, httptest.NewRequest(http.MethodGet, "/?days=3", nil), sid)
	b := rec.Body.String()
	for _, want := range []string{`"total":5`, `"answered":3`, `"overdue":1`, `"median_response_sec":120`, `"camera_id":"c1"`, `"violations":5`} {
		if !strings.Contains(b, want) {
			t.Fatalf("missing %s in %s", want, b)
		}
	}
	for _, q := range []string{"?days=0", "?days=91", "?days=x"} {
		rec = httptest.NewRecorder()
		s.handleResponseStats(rec, httptest.NewRequest(http.MethodGet, "/"+q, nil), sid)
		if rec.Code != 400 {
			t.Fatalf("%s must be 400, got %d", q, rec.Code)
		}
	}
	rec = httptest.NewRecorder()
	s.handleResponseStats(rec, httptest.NewRequest(http.MethodPost, "/", nil), sid)
	if rec.Code != 405 {
		t.Fatalf("POST must be 405, got %d", rec.Code)
	}
}
