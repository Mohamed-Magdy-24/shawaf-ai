package httpapi

import (
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"testing"
	"time"
)

func TestBuildDailyResponseRanksAndCompares(t *testing.T) {
	loc, _ := time.LoadLocation("Africa/Cairo")
	end := time.Date(2026, 11, 25, 0, 0, 0, 0, loc)
	start := end.AddDate(0, 0, -6)
	counts := map[string]int{
		"2026-11-19": 2, "2026-11-21": 7, "2026-11-23": 7, "2026-11-25": 1, // this period: 17
		"2026-11-14": 4, "2026-11-16": 4, // previous period: 8
	}
	r := buildDailyResponse("s", loc, start, end, 7, counts)
	if len(r.Days) != 7 || r.Days[0].Date != "2026-11-19" || r.Days[6].Date != "2026-11-25" {
		t.Fatalf("days wrong: %+v", r.Days)
	}
	if r.Period.Total != 17 || r.Previous.Total != 8 || r.Previous.From != "2026-11-12" || r.Previous.To != "2026-11-18" {
		t.Fatalf("totals wrong: %+v %+v", r.Period, r.Previous)
	}
	if r.ChangePct == nil || *r.ChangePct != 112.5 {
		t.Fatalf("change wrong: %v", r.ChangePct)
	}
	if r.Busiest == nil || r.Busiest.Date != "2026-11-21" || r.Busiest.Rank != 1 || r.Days[4].Rank != 2 {
		t.Fatalf("rank wrong: %+v", r.Days)
	}
	if r.Quietest == nil || r.Quietest.Count != 0 || len(r.TopDays) != 3 {
		t.Fatalf("quietest/top wrong: %+v %+v", r.Quietest, r.TopDays)
	}
	if r.Days[1].Rank != 0 {
		t.Fatal("empty day must have rank 0")
	}
}

func TestBuildDailyResponseEmptyIsHonest(t *testing.T) {
	r := buildDailyResponse("s", time.UTC, time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC), time.Date(2026, 1, 7, 0, 0, 0, 0, time.UTC), 7, map[string]int{})
	if r.Busiest != nil || r.Quietest != nil || r.ChangePct != nil || r.Period.Total != 0 || len(r.TopDays) != 0 {
		t.Fatalf("empty period must carry no peak, change or top days: %+v", r)
	}
}

func TestMetricClauseIsAllowListed(t *testing.T) {
	for _, m := range []string{"", "all", "open", "resolved", "identified"} {
		if !ports.ValidViolationMetric(m) {
			t.Fatalf("%q should be accepted", m)
		}
	}
	for _, m := range []string{"x", "all; DROP TABLE violations", "OPEN", "1=1"} {
		if ports.ValidViolationMetric(m) {
			t.Fatalf("%q must be refused", m)
		}
	}
}
