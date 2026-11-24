package postgres

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	_ "github.com/lib/pq"
)

// Concurrent ingestion load against a real PostgreSQL: nothing may be lost or duplicated, and
// re-sending the same event ids (worker retries) must be deduplicated.
func TestIngestionUnderConcurrentLoad(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(25)
	const site = "44444444-4444-4444-4444-444444444444"
	if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Load test','x','LDT','UTC',true) ON CONFLICT DO NOTHING`, site); err != nil {
		t.Fatal(err)
	}
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	seed := func(q string) {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		_, _ = tx.Exec(q, site)
		_ = tx.Commit()
	}
	cleanup := func() {
		seed(`DELETE FROM violations WHERE site_id=$1`)
		seed(`DELETE FROM events WHERE site_id=$1`)
		seed(`DELETE FROM cameras WHERE site_id=$1`)
		_, _ = db.Exec(`DELETE FROM outbox WHERE site_id=$1`, site)
	}
	cleanup()
	defer cleanup()
	seed(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'load_cam','Load','enc:x')`)

	svc := application.NewIngestionService(repo)
	const total, workers = 1500, 24
	now := time.Now().UTC()
	var next, accepted, dup, failed int64
	run := func() {
		var wg sync.WaitGroup
		for w := 0; w < workers; w++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for {
					i := atomic.AddInt64(&next, 1) - 1
					if i >= total {
						return
					}
					_, err := svc.SubmitEvent(ctx, &application.SubmitEventRequest{
						EventID: fmt.Sprintf("00000000-0000-4000-8000-%012d", i), SiteID: site, CameraID: "load_cam",
						EventType: "restricted_zone.entry.detected", Severity: domain.SeverityCritical, Confidence: 0.9,
						OccurredAt: now.Add(-time.Duration(i) * time.Millisecond),
					})
					switch {
					case err == nil:
						atomic.AddInt64(&accepted, 1)
					case err == domain.ErrDuplicateEvent:
						atomic.AddInt64(&dup, 1)
					default:
						atomic.AddInt64(&failed, 1)
						t.Logf("failure: %v", err)
					}
				}
			}()
		}
		wg.Wait()
	}
	start := time.Now()
	run()
	elapsed := time.Since(start)
	if failed != 0 || accepted != total {
		t.Fatalf("accepted=%d failed=%d of %d", accepted, failed, total)
	}
	t.Logf("%d events in %s (%.0f events/s, %d workers)", total, elapsed.Round(time.Millisecond), float64(total)/elapsed.Seconds(), workers)

	// Retry storm: the same ids again must all be duplicates.
	next, accepted = 0, 0
	run()
	if accepted != 0 || dup != total {
		t.Fatalf("retry storm: accepted=%d duplicates=%d, want 0/%d", accepted, dup, total)
	}
	var stored int
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
	_ = tx.QueryRow(`SELECT count(*) FROM events WHERE site_id=$1`, site).Scan(&stored)
	_ = tx.Commit()
	if stored != total {
		t.Fatalf("stored %d events, want %d", stored, total)
	}
}
