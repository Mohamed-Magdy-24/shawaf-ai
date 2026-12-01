package application

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zonerule"
)

type fixedRule struct{ rule zonerule.Rule }

func (f fixedRule) ZoneRuleByID(context.Context, string, string) (zonerule.Rule, bool, error) {
	return f.rule, true, nil
}

func TestZoneRulesDecideWhatIsStored(t *testing.T) {
	site := "11111111-1111-1111-1111-111111111111"
	req := func(status, emp string) *SubmitEventRequest {
		return &SubmitEventRequest{SiteID: site, CameraID: "c1", ZoneID: "rz-1", EventType: "RESTRICTED_AREA", Severity: domain.SeverityWarning,
			SubjectStatus: status, EmployeeID: emp, OccurredAt: time.Now().UTC()}
	}
	repo := &captureRepo{}
	svc := NewIngestionService(repo).WithZoneRules(fixedRule{zonerule.Rule{Name: "Press", Mode: zonerule.AuthorizedOnly, Label: "Entered the press area", Days: zonerule.AllDays, FromMin: -1, ToMin: -1}})

	if _, err := svc.SubmitEvent(context.Background(), req("IDENTIFIED", "emp-1")); !errors.Is(err, domain.ErrEventSuppressed) || repo.got != nil {
		t.Fatalf("an enrolled person in an authorized-only zone must not be stored: %v", err)
	}
	ev, err := svc.SubmitEvent(context.Background(), req("UNKNOWN", ""))
	if err != nil || ev.ZoneName != "Press" || ev.RuleText != "Entered the press area (Press)" {
		t.Fatalf("an unknown person must be stored with zone and rule: %+v %v", ev, err)
	}
}

type deptRule struct {
	fixedRule
	dept string
}

func (d deptRule) EmployeeDepartment(context.Context, string, string) (string, bool, error) {
	return d.dept, d.dept != "", nil
}

func TestZoneAllowlistAndUnverifiedMatch(t *testing.T) {
	site := "11111111-1111-1111-1111-111111111111"
	rule := zonerule.Rule{Name: "Press", Mode: zonerule.AuthorizedOnly, Days: zonerule.AllDays, FromMin: -1, ToMin: -1, AllowedDepartments: []string{"Maintenance"}}
	req := func(status string) *SubmitEventRequest {
		return &SubmitEventRequest{SiteID: site, CameraID: "c1", ZoneID: "rz-1", EventType: "RESTRICTED_AREA", Severity: domain.SeverityWarning,
			SubjectStatus: status, EmployeeID: "emp-1", OccurredAt: time.Now().UTC()}
	}
	svc := func(dept string) *IngestionService {
		return NewIngestionService(&captureRepo{}).WithZoneRules(deptRule{fixedRule{rule}, dept})
	}
	// a confirmed employee of an allowed department is let in silently
	if _, err := svc("maintenance").SubmitEvent(context.Background(), req("IDENTIFIED")); !errors.Is(err, domain.ErrEventSuppressed) {
		t.Fatalf("a confirmed allowed employee must not be stored: %v", err)
	}
	// a face match nobody confirmed is stored for review, never waved through
	ev, err := svc("maintenance").SubmitEvent(context.Background(), req("UNKNOWN_PERSON"))
	if err != nil || ev.RuleText != rule.DescribeReview() {
		t.Fatalf("an unconfirmed match must be stored for review: %+v %v", ev, err)
	}
	// a match from a department the zone does not allow is a plain violation
	ev, err = svc("Office").SubmitEvent(context.Background(), req("UNKNOWN_PERSON"))
	if err != nil || ev.RuleText != rule.Describe() {
		t.Fatalf("a match outside the allowlist is a violation: %+v %v", ev, err)
	}
	// a match the server would not accept (no such employee, or face matching off) is just an unknown person
	ev, err = svc("").SubmitEvent(context.Background(), req("UNKNOWN_PERSON"))
	if err != nil || ev.RuleText != rule.Describe() {
		t.Fatalf("an unaccepted match is a violation: %+v %v", ev, err)
	}
}
