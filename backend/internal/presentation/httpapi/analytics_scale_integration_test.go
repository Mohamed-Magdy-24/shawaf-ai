package httpapi

import (
	"context"
	"database/sql"
	"reflect"
	"runtime"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

// 60,000 violations: the SQL aggregation must equal what reading every row gives, and stay fast.
func TestAnalyticsAggregationMatchesFullScanAt60kRows(t *testing.T) {
	const rows = 60000
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'scale-test','test','Africa/Cairo')`, site, "S"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	for _, c := range []string{"cam_a", "cam_b", "cam_c"} {
		ensureTestCamera(t, db, site, c)
	}
	ctx := context.Background()
	if err := repo.WithSiteTx(ctx, site, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `INSERT INTO violations(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at)
			SELECT gen_random_uuid(), CASE WHEN g%7=0 THEN 'P'||(g%50) ELSE NULL END,
			(ARRAY['cam_a','cam_b','cam_c'])[1+g%3], $1, (ARRAY['NO_HELMET','RESTRICTED_ZONE'])[1+g%2], '',
			(ARRAY['NEW','ACKNOWLEDGED','RESOLVED','FALSE_POSITIVE'])[1+g%4], '',
			now() - (g * interval '57 seconds'), now()
			FROM generate_series(1,$2) g`, site, rows)
		return err
	}); err != nil {
		t.Skipf("cannot seed violations with this DB role: %v", err)
	}
	loc, _ := time.LoadLocation("Africa/Cairo")
	now := time.Now().UTC()
	nl := now.In(loc)
	q := ports.ViolationAggregateQuery{
		TimeZone: "Africa/Cairo", TodayStart: time.Date(nl.Year(), nl.Month(), nl.Day(), 0, 0, 0, 0, loc),
		WeekStart: now.AddDate(0, 0, -7), MonthStart: now.AddDate(0, 0, -30), WeekStartForOffenders: now.AddDate(0, 0, -7),
	}

	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	t0 := time.Now()
	want := struct {
		Total, Today, Week, Month int
		Status, Type, Camera      map[string]int
		Off                       map[string]ports.OffenderCount
		Hourly                    map[int]int
	}{Status: map[string]int{}, Type: map[string]int{}, Camera: map[string]int{}, Off: map[string]ports.OffenderCount{}, Hourly: map[int]int{}}
	var kept []ports.ViolationRecord
	if err := repo.ScanViolations(ctx, site, func(r ports.ViolationRecord) {
		kept = append(kept, r)
		c := r.CreatedAt.UTC()
		want.Total++
		if !c.Before(q.TodayStart) {
			want.Today++
			want.Hourly[c.In(loc).Hour()]++
		}
		if c.After(q.WeekStart) {
			want.Week++
		}
		if c.After(q.MonthStart) {
			want.Month++
		}
		want.Status[r.Status]++
		want.Type[r.Type]++
		want.Camera[r.CameraID]++
		k := "unidentified"
		if r.PersonID != nil && *r.PersonID != "" {
			k = *r.PersonID
		}
		o := want.Off[k]
		o.Total++
		if c.After(q.WeekStartForOffenders) {
			o.InWindow++
		}
		want.Off[k] = o
	}); err != nil {
		t.Fatal(err)
	}
	scanTime := time.Since(t0)
	runtime.ReadMemStats(&after)
	scanMB := float64(after.HeapAlloc-before.HeapAlloc) / 1e6
	_ = kept

	t1 := time.Now()
	got, err := repo.AggregateViolations(ctx, site, q)
	if err != nil {
		t.Fatal(err)
	}
	aggTime := time.Since(t1)
	if got.Total != rows || got.Total != want.Total || got.Today != want.Today || got.Week != want.Week || got.Month != want.Month {
		t.Fatalf("totals differ: sql %d/%d/%d/%d scan %d/%d/%d/%d", got.Total, got.Today, got.Week, got.Month, want.Total, want.Today, want.Week, want.Month)
	}
	if !reflect.DeepEqual(got.Status, want.Status) || !reflect.DeepEqual(got.Type, want.Type) || !reflect.DeepEqual(got.Camera, want.Camera) {
		t.Fatalf("group counts differ")
	}
	if !reflect.DeepEqual(got.Offenders, want.Off) {
		t.Fatalf("offender counts differ")
	}
	if !reflect.DeepEqual(got.Hourly, want.Hourly) {
		t.Fatalf("hourly differ: %v vs %v", got.Hourly, want.Hourly)
	}
	recent, err := repo.RecentViolations(ctx, site, 20)
	if err != nil || len(recent) != 20 || !recent[0].CreatedAt.After(recent[19].CreatedAt) {
		t.Fatalf("recent: %v %d", err, len(recent))
	}
	t.Logf("%d rows: full scan %v (about %.0f MB held), SQL aggregation %v", rows, scanTime, scanMB, aggTime)
	if aggTime > 3*time.Second {
		t.Fatalf("aggregation too slow: %v", aggTime)
	}
}
