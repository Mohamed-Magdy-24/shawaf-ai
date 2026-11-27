package postgres

import (
	"context"
	"database/sql"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	_ "github.com/lib/pq"
)

func TestChartStoreResponseDailyAndZoneDaily(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Chart test','x',$2,'UTC',true)`, site, "C"+site[:8]); err != nil {
		t.Fatal(err)
	}
	as := func(q string) {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		if _, e := tx.Exec(q, site); e != nil {
			t.Fatal(e)
		}
		_ = tx.Commit()
	}
	as(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'cc','Cam','enc:x')`)
	as(`INSERT INTO zones (site_id,zone_id,camera_id,name,polygon_geojson,risk_type) VALUES ($1,'qa','cc','Press line','[]','RESTRICTED_AREA')`)
	as(`INSERT INTO zones (site_id,zone_id,camera_id,name,polygon_geojson,risk_type) VALUES ($1,'qb','cc','Quiet zone','[]','PPE_ZONE')`)
	// 3 alerts three days ago: answered after 60 s and 120 s, one closed after 600 s, one never answered.
	as(`INSERT INTO violations (site_id,camera_id,type,status,created_at,acknowledged_at) VALUES ($1,'cc','PPE','ACKNOWLEDGED',now()-interval '3 day',now()-interval '3 day'+interval '60 second')`)
	as(`INSERT INTO violations (site_id,camera_id,type,status,created_at,acknowledged_at) VALUES ($1,'cc','PPE','ACKNOWLEDGED',now()-interval '3 day',now()-interval '3 day'+interval '120 second')`)
	as(`INSERT INTO violations (site_id,camera_id,type,status,created_at,resolved_at) VALUES ($1,'cc','PPE','RESOLVED',now()-interval '3 day',now()-interval '3 day'+interval '600 second')`)
	as(`INSERT INTO violations (site_id,camera_id,type,status,created_at) VALUES ($1,'cc','PPE','NEW',now()-interval '3 day')`)

	repo := NewPostgresRepo(db)
	ctx := context.Background()
	now := time.Now().UTC()
	iv := ports.ZoneInterval{ID: uuid.NewString(), StartedAt: now.Add(-48 * time.Hour), EndedAt: now.Add(-48*time.Hour + 100*time.Second), PeakPeople: 2, PersonSeconds: 150, Visits: 3, Closed: true}
	if err := repo.RecordZoneActivity(ctx, site, "cc", "qa", []ports.ZoneInterval{iv}); err != nil {
		t.Fatal(err)
	}

	days, tz, err := repo.ResponseDaily(ctx, site, 7)
	if err != nil || tz != "UTC" || len(days) != 7 {
		t.Fatalf("want 7 days in UTC, got %d %q %v", len(days), tz, err)
	}
	var alerts, answered, closed int
	var med float64
	for _, d := range days {
		alerts, answered, closed = alerts+d.Alerts, answered+d.Answered, closed+d.Closed
		if d.Alerts > 0 {
			med = d.MedianAnswerSec
		}
	}
	if alerts != 4 || answered != 3 || closed != 1 {
		t.Fatalf("want 4 alerts, 3 answered, 1 closed, got %d %d %d", alerts, answered, closed)
	}
	if med != 120 { // answers took 60, 120 and 600 s: the middle one
		t.Fatalf("median answer want 120 s, got %v", med)
	}
	if days[0].Day >= days[6].Day {
		t.Fatalf("days must run oldest first: %s .. %s", days[0].Day, days[6].Day)
	}

	zd, _, err := repo.ZoneDaily(ctx, site, 7)
	if err != nil {
		t.Fatal(err)
	}
	var quiet, busy bool
	visits := 0
	for _, z := range zd {
		if z.ZoneID == "qb" && z.Day == "" {
			quiet = true
		}
		if z.ZoneID == "qa" && z.Day != "" {
			busy, visits = true, visits+z.Visits
		}
	}
	if !quiet || !busy || visits != 3 {
		t.Fatalf("want the quiet zone listed and 3 visits in the busy one, got quiet=%v busy=%v visits=%d", quiet, busy, visits)
	}
	// Another site sees none of it.
	other := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Other','x',$2,'UTC',true)`, other, "O"+other[:8]); err != nil {
		t.Fatal(err)
	}
	od, _, _ := repo.ResponseDaily(ctx, other, 7)
	for _, d := range od {
		if d.Alerts != 0 {
			t.Fatal("another site's alerts leaked")
		}
	}
}
