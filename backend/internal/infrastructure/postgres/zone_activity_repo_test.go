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
	hrs, tz, err := repo.ZoneActivityHourly(ctx, siteA, now.Add(-time.Hour), now)
	if err != nil || tz != "UTC" || len(hrs) == 0 {
		t.Fatalf("hourly: %v %v %v", hrs, tz, err)
	}
	sum := 0.0
	for _, h := range hrs {
		sum += h.OccupiedSeconds
	}
	if sum < 59 || sum > 61 {
		t.Fatalf("hourly buckets must add up to the occupied time (60s), got %v", sum)
	}
	set, err := repo.ZoneSpans(ctx, siteA, now.Add(-time.Hour), now)
	if err != nil || len(set.Zones) != 2 || len(set.Spans) != 1 || set.Timezone != "UTC" {
		t.Fatalf("spans: %+v %v", set, err)
	}
	sh := []ports.Shift{{Name: "Day", StartMin: 480, EndMin: 960}, {Name: "Night", StartMin: 1320, EndMin: 360}}
	if err := repo.ReplaceShifts(ctx, siteA, sh); err != nil {
		t.Fatal(err)
	}
	got, err := repo.ListShifts(ctx, siteA)
	if err != nil || len(got) != 2 || got[0].Name != "Day" || got[1].EndMin != 360 {
		t.Fatalf("shifts: %+v %v", got, err)
	}
	_ = repo.ReplaceShifts(ctx, siteA, sh[:1])
	if got, _ = repo.ListShifts(ctx, siteA); len(got) != 1 {
		t.Fatalf("replace must swap the list: %+v", got)
	}
	if other, _ := repo.ListShifts(ctx, siteB); len(other) != 0 {
		t.Fatalf("site B sees site A shifts")
	}
	if err := repo.ReplaceShifts(ctx, siteA, []ports.Shift{{Name: "Bad", StartMin: 100, EndMin: 100}}); err == nil {
		t.Fatal("a shift with equal start and end must be refused by the database")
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

func TestHeatmapRepoAddsHitsAndIsolatesSites(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	a, b := uuid.NewString(), uuid.NewString()
	for _, s := range []string{a, b} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Heat test','x',$2,'UTC',true)`, s, "H"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, a)
	_, _ = tx.Exec(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'hc','Cam','enc:x')`, a)
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	hour := time.Now().UTC().Truncate(time.Hour)
	if err := repo.RecordHeat(ctx, a, "hc", hour, []ports.HeatCell{{X: 1, Y: 2, Hits: 3}}); err != nil {
		t.Fatal(err)
	}
	if err := repo.RecordHeat(ctx, a, "hc", hour, []ports.HeatCell{{X: 1, Y: 2, Hits: 4}, {X: 5, Y: 5, Hits: 1}}); err != nil {
		t.Fatal(err)
	}
	cells, err := repo.Heatmap(ctx, a, "hc", hour.Add(-time.Hour), hour.Add(time.Hour))
	if err != nil || len(cells) != 2 || cells[0].Hits+cells[1].Hits != 8 {
		t.Fatalf("cells %v %v", cells, err)
	}
	if err := repo.RecordHeat(ctx, b, "hc", hour, []ports.HeatCell{{X: 1, Y: 1, Hits: 1}}); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("cross-site camera must be refused: %v", err)
	}
	if other, _ := repo.Heatmap(ctx, b, "hc", hour.Add(-time.Hour), hour.Add(time.Hour)); len(other) != 0 {
		t.Fatal("site B sees site A heat")
	}
	if err := repo.RecordHeat(ctx, a, "hc", hour, []ports.HeatCell{{X: 99, Y: 0, Hits: 1}}); err == nil {
		t.Fatal("database must refuse a cell outside the grid")
	}
}

func TestGateRepoLineCountsAndSiteIsolation(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Gate test','x',$2,'UTC',true) ON CONFLICT DO NOTHING`, s, "G"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, siteA)
	_, _ = tx.Exec(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'gc','Cam','enc:x')`, siteA)
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	if _, err := repo.GateLine(ctx, siteA, "gc"); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("no line yet must be ErrNotFound, got %v", err)
	}
	if err := repo.SetGateLine(ctx, siteA, "gc", ports.GateLine{X1: .1, Y1: .5, X2: .9, Y2: .5}); err != nil {
		t.Fatal(err)
	}
	if err := repo.SetGateLine(ctx, siteA, "gc", ports.GateLine{X1: .2, Y1: .5, X2: .8, Y2: .6}); err != nil {
		t.Fatal(err)
	}
	if l, err := repo.GateLine(ctx, siteA, "gc"); err != nil || l.X1 != .2 || l.Y2 != .6 {
		t.Fatalf("line not replaced: %+v %v", l, err)
	}
	if err := repo.SetGateLine(ctx, siteA, "other", ports.GateLine{X2: 1, Y2: 1}); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("unknown camera must be ErrNotFound, got %v", err)
	}
	if err := repo.SetGateLine(ctx, siteB, "gc", ports.GateLine{X2: 1, Y2: 1}); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("another site's camera must be ErrNotFound, got %v", err)
	}
	if _, err := repo.GateLine(ctx, siteB, "gc"); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("site B must not see site A's line, got %v", err)
	}
	b := time.Now().UTC().Truncate(5 * time.Minute)
	for i := 0; i < 2; i++ {
		if err := repo.RecordGate(ctx, siteA, "gc", b, 3, 1); err != nil {
			t.Fatal(err)
		}
	}
	got, tz, err := repo.GateBuckets(ctx, siteA, b.Add(-time.Hour), b.Add(time.Hour))
	if err != nil || tz != "UTC" || len(got) != 1 || got[0].In != 6 || got[0].Out != 2 {
		t.Fatalf("counts wrong: %+v %s %v", got, tz, err)
	}
	// A retried upload with the same batch id must not count twice; a new id adds again.
	retry := ports.WithBatchID(ctx, "batch-retry-1")
	for i := 0; i < 3; i++ {
		if err := repo.RecordGate(retry, siteA, "gc", b, 5, 0); err != nil {
			t.Fatal(err)
		}
	}
	if got, _, err := repo.GateBuckets(ctx, siteA, b.Add(-time.Hour), b.Add(time.Hour)); err != nil || got[0].In != 11 {
		t.Fatalf("retry double counted: %+v %v", got, err)
	}
	if other, _, _ := repo.GateBuckets(ctx, siteB, b.Add(-time.Hour), b.Add(time.Hour)); len(other) != 0 {
		t.Fatalf("site B sees site A counts: %+v", other)
	}
	if err := repo.DeleteGateLine(ctx, siteA, "gc"); err != nil {
		t.Fatal(err)
	}
	if _, err := repo.GateLine(ctx, siteA, "gc"); !errors.Is(err, ports.ErrNotFound) {
		t.Fatal("line not deleted")
	}
}

func TestSafetyRepoRulesSignalsReviewAndIsolation(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Safety test','x',$2,'UTC',true) ON CONFLICT DO NOTHING`, s, "S"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, siteA)
	_, _ = tx.Exec(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'sc','Cam','enc:x')`, siteA)
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	if on, err := repo.EnabledRules(ctx, siteA); err != nil || len(on) != 0 {
		t.Fatalf("new site has rules on: %v %v", on, err)
	}
	if err := repo.SetRule(ctx, siteA, "fall", true); err != nil {
		t.Fatal(err)
	}
	if on, _ := repo.EnabledRules(ctx, siteA); !on["fall"] {
		t.Fatal("rule not on")
	}
	if on, _ := repo.EnabledRules(ctx, siteB); len(on) != 0 {
		t.Fatal("site B sees site A rules")
	}
	id := uuid.NewString()
	sig := ports.SafetySignal{ID: id, CameraID: "sc", Kind: "fall", OccurredAt: time.Now().UTC()}
	if err := repo.RecordSignal(ctx, siteA, sig); err != nil {
		t.Fatal(err)
	}
	if err := repo.RecordSignal(ctx, siteA, sig); err != nil { // a retry stores nothing twice
		t.Fatal(err)
	}
	if err := repo.RecordSignal(ctx, siteA, ports.SafetySignal{ID: uuid.NewString(), CameraID: "nope", Kind: "fall", OccurredAt: time.Now()}); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("unknown camera: %v", err)
	}
	list, err := repo.ListSignals(ctx, siteA, "", 10)
	if err != nil || len(list) != 1 || list[0].Status != "needs_review" {
		t.Fatalf("list: %+v %v", list, err)
	}
	if other, _ := repo.ListSignals(ctx, siteB, "", 10); len(other) != 0 {
		t.Fatal("site B sees site A signals")
	}
	if err := repo.ReviewSignal(ctx, siteB, id, "confirmed", "u"); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("site B reviewed site A's signal: %v", err)
	}
	if err := repo.ReviewSignal(ctx, siteA, id, "confirmed", "admin1"); err != nil {
		t.Fatal(err)
	}
	if l, _ := repo.ListSignals(ctx, siteA, "confirmed", 10); len(l) != 1 || l[0].ReviewedAt == nil || l[0].ReviewedBy != "admin1" {
		t.Fatalf("review not stored: %+v", l)
	}
	if l, _ := repo.ListSignals(ctx, siteA, "needs_review", 10); len(l) != 0 {
		t.Fatal("reviewed signal still needs review")
	}
}

func TestResponseStatsMedianOverdueAndIsolation(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Resp test','x',$2,'Africa/Cairo',true) ON CONFLICT DO NOTHING`, s, "R"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, siteA)
	// answered after 60 s, 120 s and 600 s; one unanswered for 3 h (overdue); one unanswered for 5 min (not overdue)
	for _, q := range []string{
		`INSERT INTO violations (site_id,camera_id,type,status,created_at,acknowledged_at) VALUES ($1,'c1','PPE','ACKNOWLEDGED',now()-interval '2 hour',now()-interval '2 hour'+interval '60 second')`,
		`INSERT INTO violations (site_id,camera_id,type,status,created_at,acknowledged_at) VALUES ($1,'c1','PPE','ACKNOWLEDGED',now()-interval '2 hour',now()-interval '2 hour'+interval '120 second')`,
		`INSERT INTO violations (site_id,camera_id,type,status,created_at,resolved_at) VALUES ($1,'c2','PPE','RESOLVED',now()-interval '2 hour',now()-interval '2 hour'+interval '600 second')`,
		`INSERT INTO violations (site_id,camera_id,type,status,created_at) VALUES ($1,'c2','PPE','NEW',now()-interval '3 hour')`,
		`INSERT INTO violations (site_id,camera_id,type,status,created_at) VALUES ($1,'c2','PPE','NEW',now()-interval '5 minute')`,
	} {
		if _, err := tx.Exec(q, siteA); err != nil {
			t.Fatal(err)
		}
	}
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	st, err := repo.ResponseStats(context.Background(), siteA, time.Now().Add(-24*time.Hour), time.Now().Add(time.Minute))
	if err != nil {
		t.Fatal(err)
	}
	if st.Total != 5 || st.Answered != 3 || st.Unanswered != 2 || st.Overdue != 1 || st.MedianSec != 120 || st.SlowestSec != 600 || st.Timezone != "Africa/Cairo" {
		t.Fatalf("stats wrong: %+v", st)
	}
	if len(st.Cameras) != 2 || st.Cameras[0].Count != 3 {
		t.Fatalf("cameras wrong: %+v", st.Cameras)
	}
	other, _ := repo.ResponseStats(context.Background(), siteB, time.Now().Add(-24*time.Hour), time.Now().Add(time.Minute))
	if other.Total != 0 {
		t.Fatalf("site B sees site A violations: %+v", other)
	}
}

func TestHeartbeatUptimeCountsStepsAndIsolatesSites(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Uptime test','x',$2,'UTC',true) ON CONFLICT DO NOTHING`, s, "U"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, siteA)
	_, _ = tx.Exec(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'uc','Cam','enc:x')`, siteA)
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	for i := 0; i < 3; i++ { // three heartbeats in one step count as one step
		if err := repo.UpdateCameraHealth(ctx, siteA, "uc", true, 10, 0); err != nil {
			t.Fatal(err)
		}
	}
	if err := repo.UpdateCameraHealth(ctx, siteA, "uc", false, 0, 0); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	got, err := repo.CameraHeartbeatUptime(ctx, siteA, now.Add(-time.Hour), now.Add(time.Minute))
	if err != nil || len(got) != 1 || got[0].Present != 1 || got[0].Expected < 1 {
		t.Fatalf("uptime wrong: %+v %v", got, err)
	}
	if other, _ := repo.CameraHeartbeatUptime(ctx, siteB, now.Add(-time.Hour), now.Add(time.Minute)); len(other) != 0 {
		t.Fatalf("site B sees site A: %+v", other)
	}
}

func TestAreaRepoSetGetDeleteAndIsolation(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Area test','x',$2,'UTC',true) ON CONFLICT DO NOTHING`, s, "A"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, siteA)
	_, _ = tx.Exec(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'ac','Cam','enc:x')`, siteA)
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	if _, err := repo.Area(ctx, siteA, "ac", ports.AreaKeepClear); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("no area yet must be ErrNotFound, got %v", err)
	}
	pts := []ports.Point{{X: .1, Y: .1}, {X: .6, Y: .1}, {X: .6, Y: .5}}
	if err := repo.SetArea(ctx, siteA, "ac", ports.AreaKeepClear, pts); err != nil {
		t.Fatal(err)
	}
	if got, err := repo.Area(ctx, siteA, "ac", ports.AreaKeepClear); err != nil || len(got) != 3 || got[2].Y != .5 {
		t.Fatalf("area not stored: %+v %v", got, err)
	}
	if err := repo.SetArea(ctx, siteB, "ac", ports.AreaKeepClear, pts); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("another site's camera must be ErrNotFound, got %v", err)
	}
	if _, err := repo.Area(ctx, siteB, "ac", ports.AreaKeepClear); !errors.Is(err, ports.ErrNotFound) {
		t.Fatal("site B must not see site A's area")
	}
	if err := repo.DeleteArea(ctx, siteA, "ac", ports.AreaKeepClear); err != nil {
		t.Fatal(err)
	}
	if _, err := repo.Area(ctx, siteA, "ac", ports.AreaKeepClear); !errors.Is(err, ports.ErrNotFound) {
		t.Fatal("area not deleted")
	}
}

func TestWeeklyTrendsFillsEmptyWeeksAndCountsCurrentWeek(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	siteA, siteB := uuid.NewString(), uuid.NewString()
	for _, s := range []string{siteA, siteB} {
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Trend test','x',$2,'Africa/Cairo',true) ON CONFLICT DO NOTHING`, s, "T"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	tx, _ := db.Begin()
	_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, siteA)
	_, _ = tx.Exec(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'tc','Cam','enc:x')`, siteA)
	_ = tx.Commit()
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	if err := repo.RecordGate(ctx, siteA, "tc", time.Now().UTC().Truncate(5*time.Minute), 4, 1); err != nil {
		t.Fatal(err)
	}
	got, tz, err := repo.WeeklyTrends(ctx, siteA, 4)
	if err != nil || tz != "Africa/Cairo" || len(got) != 4 {
		t.Fatalf("weeks wrong: %+v %s %v", got, tz, err)
	}
	if last := got[3]; last.GateIn != 4 || last.GateOut != 1 || got[0].GateIn != 0 {
		t.Fatalf("current week counts wrong: %+v", got)
	}
	if other, _, _ := repo.WeeklyTrends(ctx, siteB, 4); other[3].GateIn != 0 {
		t.Fatalf("site B sees site A: %+v", other)
	}
}
