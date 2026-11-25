package postgres

import (
	"database/sql"
	"os"
	"strings"
	"testing"
)

// The application role must not be able to edit or remove audit rows (migration 00016).
func TestAuditLogsAreAppendOnlyForRuntimeRole(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Skipf("database not reachable: %v", err)
	}
	defer db.Close()
	for _, q := range []string{
		`UPDATE audit_logs SET action='X' WHERE false`,
		`DELETE FROM audit_logs WHERE false`,
		`TRUNCATE audit_logs`,
	} {
		_, err := db.Exec(q)
		if err == nil || !strings.Contains(err.Error(), "permission denied") {
			t.Errorf("%q must be refused for the runtime role, got %v", q, err)
		}
	}
}
