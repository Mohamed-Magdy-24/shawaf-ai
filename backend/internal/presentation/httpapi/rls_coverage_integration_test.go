package httpapi

import (
	"strings"
	"testing"
)

// Every table that carries a site_id must force row level security, so a new tenant
// table cannot ship without isolation. The exemptions are deliberate and documented:
// audit_logs and ws_tickets are cross-site platform records read only by admin paths,
// outbox tables are consumed by the dispatcher role across sites, users is legacy and
// emptied by migration 00008, and partitions inherit the policy of their parent when
// queried through it.
func TestEveryTenantTableForcesRowLevelSecurity(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	exempt := map[string]string{
		"audit_logs": "platform audit trail", "ws_tickets": "short-lived tickets", "outbox": "dispatcher role",
		"outbox_dead_letter": "dispatcher role", "users": "legacy, emptied",
	}
	rows, err := db.Query(`SELECT c.relname, c.relrowsecurity, c.relforcerowsecurity,
		EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid)
		FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
		WHERE n.nspname = 'public' AND c.relkind IN ('r','p') AND NOT c.relispartition
		AND EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attname = 'site_id' AND NOT a.attisdropped)`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	checked := 0
	for rows.Next() {
		var name string
		var enabled, forced, hasPolicy bool
		if err := rows.Scan(&name, &enabled, &forced, &hasPolicy); err != nil {
			t.Fatal(err)
		}
		if _, ok := exempt[name]; ok || strings.HasPrefix(name, "events_") {
			continue
		}
		checked++
		if !enabled || !forced || !hasPolicy {
			t.Errorf("tenant table %s lacks forced row level security (enabled=%v forced=%v policy=%v)", name, enabled, forced, hasPolicy)
		}
	}
	if checked < 8 {
		t.Fatalf("expected at least 8 tenant tables, found %d", checked)
	}
}
