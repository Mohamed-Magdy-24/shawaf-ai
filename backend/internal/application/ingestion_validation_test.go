package application

import (
	"errors"
	"math"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain"
)

func TestSubmitEventRejectsInvalidEvents(t *testing.T) {
	ok := func() *SubmitEventRequest {
		return &SubmitEventRequest{SiteID: "s", CameraID: "c", EventType: "restricted_zone.entry.detected", Severity: domain.SeverityCritical, Confidence: 0.9}
	}
	bad := map[string]func(r *SubmitEventRequest){
		"severity":   func(r *SubmitEventRequest) { r.Severity = "WHATEVER" },
		"type":       func(r *SubmitEventRequest) { r.EventType = "" },
		"nan":        func(r *SubmitEventRequest) { r.Confidence = float32(math.NaN()) },
		"confidence": func(r *SubmitEventRequest) { r.Confidence = 7 },
		"future":     func(r *SubmitEventRequest) { r.OccurredAt = time.Now().Add(24 * time.Hour) },
	}
	svc := NewIngestionService(nil)
	for name, mutate := range bad {
		r := ok()
		mutate(r)
		if _, err := svc.SubmitEvent(nil, r); !errors.Is(err, ErrInvalidEvent) {
			t.Errorf("%s: expected ErrInvalidEvent, got %v", name, err)
		}
	}
	if err := validateEvent(ok()); err != nil {
		t.Fatalf("valid event rejected: %v", err)
	}
}
