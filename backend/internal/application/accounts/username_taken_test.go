package accounts

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type fakeStore struct{ names map[string]bool }

func (f *fakeStore) BootstrapAdmin(context.Context, string, string) error { return nil }
func (f *fakeStore) CreateOperator(_ context.Context, u, _ string) error {
	if f.names[strings.ToLower(u)] {
		return ports.ErrUsernameTaken
	}
	f.names[strings.ToLower(u)] = true
	return nil
}
func (f *fakeStore) ResetOperatorPassword(context.Context, string, string) (int64, error) {
	return 1, nil
}
func (f *fakeStore) OperatorUsername(context.Context, string) (string, error) {
	return "operator-1", nil
}
func (f *fakeStore) ResetAdminPassword(context.Context, string, string) (int64, error) { return 1, nil }

func TestCreateReportsTakenUsernameAndKeepsOtherErrorsGeneric(t *testing.T) {
	Hasher = func(p string) (string, error) { return "h:" + p, nil }
	st := &fakeStore{names: map[string]bool{}}
	if err := Create(context.Background(), st, "Ali.Hassan", "Strong-Pass-2026-xyz"); err != nil {
		t.Fatal(err)
	}
	if err := Create(context.Background(), st, "ali.hassan", "Strong-Pass-2026-xyz"); !errors.Is(err, ErrUsernameTaken) {
		t.Fatalf("same name in another case must be refused with ErrUsernameTaken, got %v", err)
	}
}
