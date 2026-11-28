// Package zonerule holds the rules an operator gives a drawn zone and decides, without any
// framework or database, whether something seen inside the zone is a violation.
package zonerule

import (
	"errors"
	"strings"
	"time"
)

// Mode says who the zone is closed to.
type Mode string

const (
	// Forbidden: nobody may be inside while the rule is active.
	Forbidden Mode = "FORBIDDEN"
	// AuthorizedOnly: enrolled staff may be inside, everyone else is a violation.
	AuthorizedOnly Mode = "AUTHORIZED_ONLY"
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
}

// Normalize trims text and fills the documented defaults, then validates.
func (r Rule) Normalize() (Rule, error) {
	r.Name = strings.TrimSpace(r.Name)
	r.Label = strings.TrimSpace(r.Label)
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
	if (r.FromMin == -1) != (r.ToMin == -1) {
		return r, ErrInvalid
	}
	if r.FromMin != -1 && (r.FromMin < 0 || r.FromMin > 1439 || r.ToMin < 0 || r.ToMin > 1439 || r.FromMin == r.ToMin) {
		return r, ErrInvalid
	}
	return r, nil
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

// Violates decides whether a person seen in the zone at that instant breaks the rule.
// identified is true when the person was matched to an enrolled employee.
func (r Rule) Violates(identified bool, at time.Time) bool {
	if !r.ActiveAt(at) {
		return false
	}
	return !(r.Mode == AuthorizedOnly && identified)
}

// Describe is the sentence stored with a violation: what the rule said and where.
func (r Rule) Describe() string {
	what := r.Label
	if what == "" {
		if r.Mode == AuthorizedOnly {
			what = "Entry by someone who is not authorized"
		} else {
			what = "Entry is forbidden"
		}
	}
	return what + " (" + r.Name + ")"
}
