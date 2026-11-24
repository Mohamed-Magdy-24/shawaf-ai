package postgres

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	_ "github.com/lib/pq"
)

// A worker token alone must not create events for a camera that does not exist, or for a camera
// that belongs to a different site.
func TestIngestionRejectsUnregisteredAndCrossSiteCameras(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	const siteA, siteB = "55555555-5555-4555-8555-555555555551", "55555555-5555-4555-8555-555555555552"
	for i, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Bind test','x',$2,'UTC',true) ON CONFLICT DO NOTHING`, s, []string{"BTA", "BTB"}[i]); err != nil {
			t.Fatal(err)
		}
	}
	seed := func(site, q string) {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		_, _ = tx.Exec(q, site)
		_ = tx.Commit()
	}
	cleanup := func() {
		for _, s := range []string{siteA, siteB} {
			seed(s, `DELETE FROM violations WHERE site_id=$1`)
			seed(s, `DELETE FROM events WHERE site_id=$1`)
			seed(s, `DELETE FROM cameras WHERE site_id=$1`)
			_, _ = db.Exec(`DELETE FROM outbox WHERE site_id=$1`, s)
		}
	}
	cleanup()
	defer cleanup()
	seed(siteA, `INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'bind_cam','Bind','enc:x')`)

	svc := application.NewIngestionService(NewPostgresRepo(db))
	submit := func(id, site, cam string) error {
		_, err := svc.SubmitEvent(context.Background(), &application.SubmitEventRequest{EventID: id, SiteID: site, CameraID: cam,
			EventType: "restricted_zone.entry.detected", Severity: domain.SeverityCritical, Confidence: 0.9, OccurredAt: time.Now().UTC()})
		return err
	}
	if err := submit("00000000-0000-4000-8000-000000000a01", siteA, "bind_cam"); err != nil {
		t.Fatalf("registered camera rejected: %v", err)
	}
	if err := submit("00000000-0000-4000-8000-000000000a02", siteA, "no_such_cam"); !errors.Is(err, application.ErrInvalidEvent) {
		t.Fatalf("unknown camera must be ErrInvalidEvent, got %v", err)
	}
	if err := submit("00000000-0000-4000-8000-000000000a03", siteB, "bind_cam"); !errors.Is(err, application.ErrInvalidEvent) {
		t.Fatalf("another site's camera must be ErrInvalidEvent, got %v", err)
	}
}
