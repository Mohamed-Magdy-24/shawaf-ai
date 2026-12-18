// Package zonerule holds the rules an operator gives a drawn zone and decides, without any
// framework or database, whether something seen inside the zone is a violation.
package zonerule

import (
	"errors"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/textnorm"
)

// Mode says who the zone is closed to.
type Mode string

const (
	// Forbidden: nobody may be inside while the rule is active.
	Forbidden Mode = "FORBIDDEN"
	// AuthorizedOnly: enrolled staff may be inside, everyone else is a violation.
	AuthorizedOnly Mode = "AUTHORIZED_ONLY"
)

const (
	MaxAllowedDepartments = 20
	MaxDepartmentLen      = 100
)

// AllDays is the Monday..Sunday bitmask (bit 0 = Monday).
const AllDays = 127

const (
	MaxNameLen  = 150
	MaxLabelLen = 200
)

var ErrInvalid = errors.New("invalid zone rule")

// Rule is one zone's name and rules. From and To are minutes after local midnight; both -1 means all day.
type Rule struct {
	Name     string
	Mode     Mode
	Label    string
	Days     int
	FromMin  int
	ToMin    int
	Timezone string
	// AllowedDepartments narrows AuthorizedOnly: when not empty, only enrolled staff of these departments
	// (compared ignoring case) may be inside. Empty means any enrolled employee.
	AllowedDepartments []string
}

// Normalize trims text and fills the documented defaults, then validates.
func (r Rule) Normalize() (Rule, error) {
	r.Name = textnorm.NFC(r.Name)
	r.Label = textnorm.NFC(r.Label)
	if r.Mode == "" {
		r.Mode = Forbidden
	}
	if r.Days == 0 {
		r.Days = AllDays
	}
	if r.Mode != Forbidden && r.Mode != AuthorizedOnly {
		return r, ErrInvalid
	}
	if r.Name == "" || len(r.Name) > MaxNameLen || len(r.Label) > MaxLabelLen || r.Days < 1 || r.Days > AllDays {
		return r, ErrInvalid
	}
	deps, err := normalizeDepartments(r.AllowedDepartments)
	if err != nil || (len(deps) > 0 && r.Mode != AuthorizedOnly) {
		return r, ErrInvalid
	}
	r.AllowedDepartments = deps
	if (r.FromMin == -1) != (r.ToMin == -1) {
		return r, ErrInvalid
	}
	if r.FromMin != -1 && (r.FromMin < 0 || r.FromMin > 1439 || r.ToMin < 0 || r.ToMin > 1439 || r.FromMin == r.ToMin) {
		return r, ErrInvalid
	}
	return r, nil
}

// normalizeDepartments trims, drops blanks and repeats (ignoring case) and enforces the size limits.
func normalizeDepartments(in []string) ([]string, error) {
	var out []string
	seen := map[string]bool{}
	for _, d := range in {
		d = textnorm.NFC(d)
		if d == "" || seen[textnorm.Key(d)] {
			continue
		}
		if len(d) > MaxDepartmentLen {
			return nil, ErrInvalid
		}
		seen[textnorm.Key(d)] = true
		out = append(out, d)
	}
	if len(out) > MaxAllowedDepartments {
		return nil, ErrInvalid
	}
	return out, nil
}

// ActiveAt reports whether the schedule covers the instant. Ranges that end before they
// start run overnight, and then the day bit is the day the range started on.
func (r Rule) ActiveAt(at time.Time) bool {
	loc := time.UTC
	if l, err := time.LoadLocation(r.Timezone); err == nil && r.Timezone != "" {
		loc = l
	}
	t := at.In(loc)
	day := (int(t.Weekday()) + 6) % 7
	if r.FromMin == -1 {
		return r.Days&(1<<day) != 0
	}
	min := t.Hour()*60 + t.Minute()
	if r.FromMin < r.ToMin {
		return r.Days&(1<<day) != 0 && min >= r.FromMin && min < r.ToMin
	}
	if min >= r.FromMin {
		return r.Days&(1<<day) != 0
	}
	if min < r.ToMin {
		return r.Days&(1<<((day+6)%7)) != 0
	}
	return false
}

// Outcome is what a rule makes of one person inside the zone.
type Outcome int

const (
	// Allowed: nothing to store.
	Allowed Outcome = iota
	// Violation: store it as a violation.
	Violation
	// NeedsReview: a face matched somebody the zone allows, but nobody confirmed it, so a person must check.
	NeedsReview
)

// Person is what is known about whoever was seen in the zone.
type Person struct {
	// Verified: a person confirmed the identity.
	Verified bool
	// Lead: a face match to an enrolled employee that nobody confirmed yet.
	Lead bool
	// Department of the verified or matched employee.
	Department string
}

// Assess decides what the rule makes of the person at that instant. A face match is only a lead, so it
// never lets someone through silently: when the zone would allow the matched employee it asks for review.
func (r Rule) Assess(p Person, at time.Time) Outcome {
	if !r.ActiveAt(at) {
		return Allowed
	}
	if r.Mode != AuthorizedOnly {
		return Violation
	}
	known := p.Verified || p.Lead
	if !known || !r.allows(p.Department) {
		return Violation
	}
	if p.Verified {
		return Allowed
	}
	return NeedsReview
}

// Violates decides whether a person seen in the zone at that instant breaks the rule.
// identified is true when the person was matched to an enrolled employee.
func (r Rule) Violates(identified bool, at time.Time) bool {
	return r.ViolatesFor(identified, "", at)
}

// ViolatesFor is Violates with the matched employee's department, so a zone can be limited to some departments.
func (r Rule) ViolatesFor(identified bool, department string, at time.Time) bool {
	return r.Assess(Person{Verified: identified, Department: department}, at) == Violation
}

// allows reports whether an enrolled employee of that department may be inside an authorized-only zone.
func (r Rule) allows(department string) bool {
	if len(r.AllowedDepartments) == 0 {
		return true
	}
	for _, d := range r.AllowedDepartments {
		if strings.EqualFold(d, strings.TrimSpace(department)) {
			return true
		}
	}
	return false
}

// DescribeReview is the sentence stored when a face matched somebody the zone allows but nobody confirmed it.
func (r Rule) DescribeReview() string {
	return "Identity not verified, needs review: matched an employee this zone allows (" + r.Name + ")"
}

// Describe is the sentence stored with a violation: what the rule said and where.
func (r Rule) Describe() string {
	what := r.Label
	if what == "" {
		if r.Mode == AuthorizedOnly && len(r.AllowedDepartments) > 0 {
			what = "Entry by someone outside " + strings.Join(r.AllowedDepartments, ", ")
		} else if r.Mode == AuthorizedOnly {
			what = "Entry by someone who is not authorized"
		} else {
			what = "Entry is forbidden"
		}
	}
	return what + " (" + r.Name + ")"
}
