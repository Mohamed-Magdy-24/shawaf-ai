package zoneshift

import (
	"testing"
	"time"
)

func TestOvernightShiftAndDayShift(t *testing.T) {
	loc, _ := time.LoadLocation("Africa/Cairo")
	at := func(d, h, m int) time.Time { return time.Date(2026, 11, d, h, m, 0, 0, loc) }
	shifts := []Shift{{ID: "d", Name: "Day", StartMin: 8 * 60, EndMin: 16 * 60}, {ID: "n", Name: "Night", StartMin: 22 * 60, EndMin: 6 * 60}}
	ivs := []Interval{
		{"z1", at(10, 9, 0), at(10, 10, 0)},  // 1 h in the day shift
		{"z1", at(10, 23, 0), at(11, 1, 0)},  // 2 h in the night shift, across midnight
		{"z2", at(10, 17, 0), at(10, 18, 0)}, // between shifts: counts for nobody
	}
	res := Compute(shifts, []string{"z1", "z2"}, ivs, loc, at(10, 0, 0), at(11, 12, 0))
	get := func(sh, z string) Result {
		for _, r := range res {
			if r.ShiftID == sh && r.ZoneID == z {
				return r
			}
		}
		t.Fatalf("missing %s %s", sh, z)
		return Result{}
	}
	if r := get("d", "z1"); r.OccupiedSeconds != 3600 || r.AvailableSeconds != 12*3600 {
		t.Fatalf("day z1: %+v", r)
	}
	if r := get("n", "z1"); r.OccupiedSeconds != 7200 {
		t.Fatalf("night z1: %+v", r)
	}
	if r := get("d", "z2"); r.OccupiedSeconds != 0 {
		t.Fatalf("z2 between shifts must be 0: %+v", r)
	}
	if r := get("n", "z1"); r.AvailableSeconds != 14*3600 {
		t.Fatalf("night available: %v", r.AvailableSeconds)
	}
}

func TestShiftNotYetStartedHasNoAvailableTime(t *testing.T) {
	loc := time.UTC
	now := time.Date(2026, 11, 10, 7, 0, 0, 0, loc)
	res := Compute([]Shift{{ID: "d", Name: "Day", StartMin: 8 * 60, EndMin: 16 * 60}}, []string{"z"}, nil, loc, now.Add(-time.Hour), now)
	if res[0].AvailableSeconds != 0 || res[0].Pct() != 0 {
		t.Fatalf("%+v", res[0])
	}
}
