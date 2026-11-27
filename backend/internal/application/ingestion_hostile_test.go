package application

import (
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain"
)

func goodHostileBaseEvent() SubmitEventRequest {
	return SubmitEventRequest{EventID: "evt_1:abc-2.x", SiteID: "s", CameraID: "cam1", EventType: "INTRUSION",
		Severity: domain.SeverityWarning, OccurredAt: time.Now(), Confidence: 0.7, SnapshotRelPath: "site/cam1/2026/11/27/a.jpg",
		BBox: []float64{0.1, 0.2, 0.3, 0.4}}
}

func TestValidateEventRejectsHostileFieldsEdgeFuzz(t *testing.T) {
	ok := goodHostileBaseEvent()
	if err := validateEvent(&ok); err != nil {
		t.Fatalf("a normal event must pass: %v", err)
	}
	cases := map[string]func(*SubmitEventRequest){
		"quote in event id":      func(r *SubmitEventRequest) { r.EventID = "x'; DROP TABLE events;--" },
		"long event id":          func(r *SubmitEventRequest) { r.EventID = strings.Repeat("a", 65) },
		"nul in camera":          func(r *SubmitEventRequest) { r.CameraID = "cam\x00x" },
		"newline in employee":    func(r *SubmitEventRequest) { r.EmployeeName = "a\nb" },
		"parent dir in snapshot": func(r *SubmitEventRequest) { r.SnapshotRelPath = "../../etc/passwd" },
		"absolute snapshot":      func(r *SubmitEventRequest) { r.SnapshotRelPath = "/etc/passwd" },
		"backslash snapshot":     func(r *SubmitEventRequest) { r.SnapshotRelPath = `a\b.jpg` },
		"huge bbox":              func(r *SubmitEventRequest) { r.BBox = make([]float64, 100000) },
	}
	for name, mutate := range cases {
		r := goodHostileBaseEvent()
		mutate(&r)
		if err := validateEvent(&r); !errors.Is(err, ErrInvalidEvent) {
			t.Errorf("%s: expected ErrInvalidEvent, got %v", name, err)
		}
	}
	empty := goodHostileBaseEvent()
	empty.EventID = ""
	if err := validateEvent(&empty); err != nil {
		t.Fatalf("a missing event id is generated server side and must pass: %v", err)
	}
}
