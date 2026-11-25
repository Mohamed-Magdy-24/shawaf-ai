package application

import (
	"context"
	"errors"
	"testing"
)

func TestSubmitEventRejectsMissingIDsAsInvalidEvent(t *testing.T) {
	svc := NewIngestionService(nil)
	_, err := svc.SubmitEvent(context.Background(), &SubmitEventRequest{})
	if !errors.Is(err, ErrInvalidEvent) {
		t.Fatalf("want ErrInvalidEvent, got %v", err)
	}
}
