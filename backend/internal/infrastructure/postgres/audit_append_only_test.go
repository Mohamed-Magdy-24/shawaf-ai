package postgres

import (
	"context"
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
	ctx := context.Background()
	conn, err := db.Conn(ctx)
	if err != nil {
		t.Skipf("database not reachable: %v", err)
	}
	defer conn.Close()
	var exists bool
	if conn.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='app_runtime')`).Scan(&exists) != nil || !exists {
		t.Skip("no app_runtime role in this database")
	}
	// CI connects as a privileged user; act as the runtime role either way.
	if _, err := conn.ExecContext(ctx, `SET ROLE app_runtime`); err != nil {
		t.Skipf("cannot act as app_runtime: %v", err)
	}
	for _, q := range []string{
		`UPDATE audit_logs SET action='X' WHERE false`,
		`DELETE FROM audit_logs WHERE false`,
		`TRUNCATE audit_logs`,
	} {
		_, err := conn.ExecContext(ctx, q)
		if err == nil || !strings.Contains(err.Error(), "permission denied") {
			t.Errorf("%q must be refused for the runtime role, got %v", q, err)
		}
	}
}
