package httpapi

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

// Real database: two usernames that differ only in letter case must never become two accounts.
func TestUsernamesAreUniqueIgnoringCaseInTheDatabase(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	store := postgres.NewDBFromPool(db)
	name := "Case-" + uuid.NewString()[:8]
	pw := uuid.NewString() + uuid.NewString()
	if err := accounts.Create(context.Background(), store, name, pw); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Exec(`DELETE FROM operators WHERE lower(username)=lower($1)`, name) })
	if err := accounts.Create(context.Background(), store, strings.ToUpper(name), pw); !errors.Is(err, accounts.ErrUsernameTaken) {
		t.Fatalf("upper-case copy must be refused, got %v", err)
	}
	if err := accounts.Create(context.Background(), store, name, pw); !errors.Is(err, accounts.ErrUsernameTaken) {
		t.Fatalf("exact copy must be refused, got %v", err)
	}
}
