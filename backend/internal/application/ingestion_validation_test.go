package application

import (
	"context"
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

type captureRepo struct {
	domain.EventRepository
	got *domain.Event
}

func (c *captureRepo) InsertEvent(_ context.Context, e *domain.Event) error { c.got = e; return nil }

// Events must carry the model identity the worker reported, and nothing invented when it reports none.
func TestSubmitEventDoesNotInventModelIdentity(t *testing.T) {
	repo := &captureRepo{}
	svc := NewIngestionService(repo)
	base := SubmitEventRequest{SiteID: "s", CameraID: "c", EventType: "restricted_zone.entry.detected", Severity: domain.SeverityCritical, Confidence: 0.9}

	empty := base
	if _, err := svc.SubmitEvent(context.Background(), &empty); err != nil {
		t.Fatal(err)
	}
	if repo.got.ModelID != "" || repo.got.ModelVersion != "" {
		t.Errorf("model identity invented: %q %q", repo.got.ModelID, repo.got.ModelVersion)
	}
	real := base
	real.ModelID, real.ModelVersion = "yolox_nano_int8", "2.3.1"
	if _, err := svc.SubmitEvent(context.Background(), &real); err != nil {
		t.Fatal(err)
	}
	if repo.got.ModelID != "yolox_nano_int8" || repo.got.ModelVersion != "2.3.1" {
		t.Errorf("reported model identity not kept: %q %q", repo.got.ModelID, repo.got.ModelVersion)
	}
}
