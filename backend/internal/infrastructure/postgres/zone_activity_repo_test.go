package postgres

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	_ "github.com/lib/pq"
)

func TestZoneActivityRepoUpsertsClipsToWindowAndIsolatesSites(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	// Fresh sites each run: the runtime role cannot DELETE occupancy rows (history is append/upsert only).
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Zone test','x',$2,'UTC',true) ON CONFLICT DO NOTHING`, s, "Z"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	as := func(site, q string) {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		_, _ = tx.Exec(q, site)
		_ = tx.Commit()
	}
	as(siteA, `INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'zc','Cam','enc:x')`)
	as(siteA, `INSERT INTO zones (site_id,zone_id,camera_id,name,polygon_geojson,risk_type) VALUES ($1,'za','zc','Press line','[]','RESTRICTED_AREA')`)
	as(siteA, `INSERT INTO zones (site_id,zone_id,camera_id,name,polygon_geojson,risk_type) VALUES ($1,'zb','zc','Packing','[]','PPE_ZONE')`)

	repo := NewPostgresRepo(db)
	ctx := context.Background()
	now := time.Now().UTC()
	id := uuid.NewString()
	iv := ports.ZoneInterval{ID: id, StartedAt: now.Add(-100 * time.Second), EndedAt: now.Add(-60 * time.Second), PeakPeople: 1, PersonSeconds: 40, Visits: 1}
	if err := repo.RecordZoneActivity(ctx, siteA, "zc", "za", []ports.ZoneInterval{iv}); err != nil {
		t.Fatal(err)
	}
	iv.EndedAt, iv.PersonSeconds, iv.PeakPeople, iv.Closed = now.Add(-40*time.Second), 60, 2, true // same interval, grown
	if err := repo.RecordZoneActivity(ctx, siteA, "zc", "za", []ports.ZoneInterval{iv}); err != nil {
		t.Fatal(err)
	}
	// a stale repeat must not shrink it
	old := iv
	old.EndedAt, old.PersonSeconds = now.Add(-90*time.Second), 5
	_ = repo.RecordZoneActivity(ctx, siteA, "zc", "za", []ports.ZoneInterval{old})

	rows, err := repo.ZoneActivity(ctx, siteA, now.Add(-time.Hour), now)
	if err != nil || len(rows) != 2 {
		t.Fatalf("want both zones, got %v %v", rows, err)
	}
	var press, pack ports.ZoneActivitySummary
	for _, r := range rows {
		if r.ZoneID == "za" {
			press = r
		} else {
			pack = r
		}
	}
	if press.ZoneName != "Press line" || press.OccupiedSeconds < 59 || press.OccupiedSeconds > 61 || press.PeakPeople != 2 || press.Visits != 1 || press.LastActive == nil {
		t.Fatalf("press line wrong: %+v", press)
	}
	if pack.OccupiedSeconds != 0 || pack.Visits != 0 || pack.LastActive != nil {
		t.Fatalf("unused zone must be zero: %+v", pack)
	}
	// window that starts mid-interval only counts the overlap
	rows, _ = repo.ZoneActivity(ctx, siteA, now.Add(-70*time.Second), now)
	for _, r := range rows {
		if r.ZoneID == "za" && (r.OccupiedSeconds < 29 || r.OccupiedSeconds > 31) {
			t.Fatalf("overlap not clipped: %v", r.OccupiedSeconds)
		}
	}
	// unknown zone / other site
	if err := repo.RecordZoneActivity(ctx, siteA, "zc", "nope", []ports.ZoneInterval{iv}); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("unknown zone should be ErrNotFound, got %v", err)
	}
	if err := repo.RecordZoneActivity(ctx, siteB, "zc", "za", []ports.ZoneInterval{iv}); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("cross-site write must be refused, got %v", err)
	}
	if rows, _ := repo.ZoneActivity(ctx, siteB, now.Add(-time.Hour), now); len(rows) != 0 {
		t.Fatalf("site B sees site A zones: %v", rows)
	}
}
