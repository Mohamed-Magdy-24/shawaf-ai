package postgres

import (
	"context"
	"database/sql"
	"os"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	_ "github.com/lib/pq"
)

// A face match claimed by the worker is a lead. It is stored only for an active employee of the site
// while the admin switch is on; with the switch off, or for an unknown employee, the event is anonymous.
func TestIngestionAcceptsFaceLeadOnlyWhenSwitchedOnForARealEmployee(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	const site = "55555555-5555-4555-8555-555555555561"
	if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Lead test','x','LDT','UTC',true) ON CONFLICT DO NOTHING`, site); err != nil {
		t.Skipf("cannot create site: %v", err)
	}
	run := func(q string, args ...interface{}) {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		if _, err := tx.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
		_ = tx.Commit()
	}
	cleanup := func() {
		for _, q := range []string{`DELETE FROM violations WHERE site_id=$1`, `DELETE FROM events WHERE site_id=$1`, `DELETE FROM cameras WHERE site_id=$1`,
			`UPDATE site_identity_settings SET face_matching=false, cross_camera_linking=false WHERE site_id=$1`, `DELETE FROM employees WHERE site_id=$1`} {
			run(q, site)
		}
		_, _ = db.Exec(`DELETE FROM outbox WHERE site_id=$1`, site)
	}
	cleanup()
	defer cleanup()
	run(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'lead_cam','Lead','enc:x')`, site)
	run(`INSERT INTO employees (site_id, employee_id, full_name, department) VALUES ($1,'EL1','Lead Person','Ops')`, site)

	svc := application.NewIngestionService(NewPostgresRepo(db))
	n := 0
	submit := func(emp string) (string, string, string) {
		n++
		id := "00000000-0000-4000-8000-0000000b0" + string(rune('0'+n)) + "01"
		if _, err := svc.SubmitEvent(context.Background(), &application.SubmitEventRequest{EventID: id, SiteID: site, CameraID: "lead_cam",
			EventType: "restricted_zone.entry.detected", Severity: domain.SeverityCritical, Confidence: 0.9, OccurredAt: time.Now().UTC(), EmployeeID: emp}); err != nil {
			t.Fatal(err)
		}
		var person, name, status sql.NullString
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		_ = tx.QueryRow(`SELECT v.person_id, e.employee_name, e.subject_status FROM violations v JOIN events e ON e.event_id::text=v.event_id::text AND e.site_id=v.site_id WHERE v.id=$1::uuid`, id).Scan(&person, &name, &status)
		_ = tx.Commit()
		return person.String, name.String, status.String
	}
	if p, _, _ := submit("EL1"); p != "" {
		t.Fatalf("switch is off by default, the claim must be dropped, got %q", p)
	}
	run(`INSERT INTO site_identity_settings (site_id, face_matching) VALUES ($1, true) ON CONFLICT (site_id) DO UPDATE SET face_matching=true`, site)
	if p, nm, st := submit("EL1"); p != "EL1" || nm != "Lead Person" || st != "IDENTIFIED_LEAD" {
		t.Fatalf("switched on, a real employee must be stored as a lead: %q %q %q", p, nm, st)
	}
	if p, _, _ := submit("NOPE"); p != "" {
		t.Fatalf("unknown employee must be dropped, got %q", p)
	}
	run(`UPDATE employees SET is_active=false WHERE site_id=$1`, site)
	if p, _, _ := submit("EL1"); p != "" {
		t.Fatalf("inactive employee must be dropped, got %q", p)
	}
}
