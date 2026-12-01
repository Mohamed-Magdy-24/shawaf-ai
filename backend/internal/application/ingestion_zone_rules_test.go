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

func (d deptRule) EmployeeDepartment(context.Context, string, string) (string, error) { return d.dept, nil }

func TestZoneAllowlistChecksDepartment(t *testing.T) {
	site := "11111111-1111-1111-1111-111111111111"
	rule := zonerule.Rule{Name: "Press", Mode: zonerule.AuthorizedOnly, Days: zonerule.AllDays, FromMin: -1, ToMin: -1, AllowedDepartments: []string{"Maintenance"}}
	req := &SubmitEventRequest{SiteID: site, CameraID: "c1", ZoneID: "rz-1", EventType: "RESTRICTED_AREA", Severity: domain.SeverityWarning,
		SubjectStatus: "IDENTIFIED", EmployeeID: "emp-1", OccurredAt: time.Now().UTC()}

	allowed := NewIngestionService(&captureRepo{}).WithZoneRules(deptRule{fixedRule{rule}, "maintenance"})
	if _, err := allowed.SubmitEvent(context.Background(), req); !errors.Is(err, domain.ErrEventSuppressed) {
		t.Fatalf("an employee of an allowed department must not be stored: %v", err)
	}
	other := NewIngestionService(&captureRepo{}).WithZoneRules(deptRule{fixedRule{rule}, "Office"})
	if ev, err := other.SubmitEvent(context.Background(), req); err != nil || ev == nil {
		t.Fatalf("an employee of another department must be stored: %v", err)
	}
}
