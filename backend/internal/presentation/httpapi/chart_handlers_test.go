package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestChartDaysIsBounded(t *testing.T) {
	for q, want := range map[string]int{"": 200, "?days=7": 200, "?days=90": 200, "?days=6": 400, "?days=91": 400, "?days=x": 400, "?days=-3": 400} {
		rec := httptest.NewRecorder()
		_, ok := chartDays(rec, httptest.NewRequest(http.MethodGet, "/x"+q, nil))
		got := 200
		if !ok {
			got = rec.Code
		}
		if got != want {
			t.Errorf("%q: want %d, got %d", q, want, got)
		}
	}
}
