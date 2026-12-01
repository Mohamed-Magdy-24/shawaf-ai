package zonerule

import (
	"testing"
	"time"
)

func at(s string) time.Time {
	t, err := time.Parse("2006-01-02 15:04", s)
	if err != nil {
		panic(err)
	}
	return t
}

func TestNormalizeRejectsBad(t *testing.T) {
	bad := []Rule{
		{Name: " "}, {Name: "a", Mode: "X"}, {Name: "a", FromMin: 5, ToMin: -1},
		{Name: "a", FromMin: 60, ToMin: 60}, {Name: "a", Days: 200, FromMin: -1, ToMin: -1},
	}
	for i, r := range bad {
		if _, err := r.Normalize(); err == nil {
			t.Fatalf("case %d accepted", i)
		}
	}
	r, err := Rule{Name: " Press ", FromMin: -1, ToMin: -1}.Normalize()
	if err != nil || r.Name != "Press" || r.Mode != Forbidden || r.Days != AllDays {
		t.Fatalf("defaults wrong: %+v %v", r, err)
	}
}

func TestModes(t *testing.T) {
	r := Rule{Name: "Press", Mode: Forbidden, Days: AllDays, FromMin: -1, ToMin: -1}
	if !r.Violates(true, at("2026-11-28 10:00")) || !r.Violates(false, at("2026-11-28 10:00")) {
		t.Fatal("forbidden must flag everyone")
	}
	r.Mode = AuthorizedOnly
	if r.Violates(true, at("2026-11-28 10:00")) || !r.Violates(false, at("2026-11-28 10:00")) {
		t.Fatal("authorized-only must allow enrolled staff and flag the rest")
	}
}

func TestSchedule(t *testing.T) {
	// 2026-11-28 is a Saturday. Weekdays only, 08:00-17:00.
	r := Rule{Name: "Z", Mode: Forbidden, Days: 31, FromMin: 480, ToMin: 1020}
	if r.Violates(false, at("2026-11-28 10:00")) {
		t.Fatal("Saturday must be outside")
	}
	if !r.Violates(false, at("2026-11-27 10:00")) || r.Violates(false, at("2026-11-27 18:00")) {
		t.Fatal("Friday window wrong")
	}
	// Overnight 22:00-06:00 on Friday starts Friday night and runs into Saturday morning.
	n := Rule{Name: "Z", Mode: Forbidden, Days: 1 << 4, FromMin: 1320, ToMin: 360}
	if !n.Violates(false, at("2026-11-27 23:00")) || !n.Violates(false, at("2026-11-28 05:00")) {
		t.Fatal("overnight window missed")
	}
	if n.Violates(false, at("2026-11-28 23:00")) || n.Violates(false, at("2026-11-27 05:00")) {
		t.Fatal("overnight window too wide")
	}
}

func TestTimezone(t *testing.T) {
	r := Rule{Name: "Z", Mode: Forbidden, Days: AllDays, FromMin: 480, ToMin: 1020, Timezone: "Africa/Cairo"}
	if !r.ActiveAt(at("2026-11-28 07:00")) { // 09:00 in Cairo (UTC+2)
		t.Fatal("must use the site timezone")
	}
}

func TestDescribe(t *testing.T) {
	r := Rule{Name: "Press", Mode: Forbidden, Label: "Entered press area"}
	if r.Describe() != "Entered press area (Press)" {
		t.Fatal(r.Describe())
	}
	if (Rule{Name: "Dock", Mode: AuthorizedOnly}).Describe() == "" {
		t.Fatal("empty")
	}
}

func TestAllowedDepartments(t *testing.T) {
	now := at("2026-11-27 10:00")
	r := Rule{Name: "Press", Mode: AuthorizedOnly, FromMin: -1, ToMin: -1, AllowedDepartments: []string{" Maintenance ", "maintenance", "", "Press"}}
	r, err := r.Normalize()
	if err != nil || len(r.AllowedDepartments) != 2 {
		t.Fatalf("departments must be trimmed and de-duplicated: %+v %v", r.AllowedDepartments, err)
	}
	if r.ViolatesFor(true, "MAINTENANCE", now) {
		t.Fatal("an employee of an allowed department must be let in")
	}
	if !r.ViolatesFor(true, "Office", now) || !r.ViolatesFor(true, "", now) {
		t.Fatal("an enrolled employee of another department must be flagged")
	}
	if !r.ViolatesFor(false, "Press", now) {
		t.Fatal("an unidentified person must be flagged")
	}
	open := Rule{Name: "Press", Mode: AuthorizedOnly, FromMin: -1, ToMin: -1}
	if open.ViolatesFor(true, "Office", now) {
		t.Fatal("without a list any enrolled employee is allowed")
	}
	if _, err := (Rule{Name: "a", Mode: Forbidden, FromMin: -1, ToMin: -1, AllowedDepartments: []string{"X"}}).Normalize(); err == nil {
		t.Fatal("a list makes no sense on a forbidden zone")
	}
}

func TestAssessNeedsReviewForUnconfirmedMatch(t *testing.T) {
	now := at("2026-11-27 10:00")
	r := Rule{Name: "Press", Mode: AuthorizedOnly, Days: AllDays, FromMin: -1, ToMin: -1, AllowedDepartments: []string{"Maintenance"}}
	cases := []struct {
		p    Person
		want Outcome
	}{
		{Person{Verified: true, Department: "Maintenance"}, Allowed},
		{Person{Lead: true, Department: "Maintenance"}, NeedsReview},
		{Person{Lead: true, Department: "Office"}, Violation},
		{Person{}, Violation},
	}
	for i, c := range cases {
		if got := r.Assess(c.p, now); got != c.want {
			t.Fatalf("case %d: got %v want %v", i, got, c.want)
		}
	}
	if (Rule{Name: "X", Mode: Forbidden, Days: AllDays, FromMin: -1, ToMin: -1}).Assess(Person{Verified: true}, now) != Violation {
		t.Fatal("forbidden flags everyone")
	}
}
