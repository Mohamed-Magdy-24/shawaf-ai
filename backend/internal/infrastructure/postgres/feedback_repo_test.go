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

func TestFeedbackRepoVerdictsSummaryExportAndIsolation(t *testing.T) {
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
		if _, err := db.Exec(`INSERT INTO sites (id,name,location,code,timezone,is_active) VALUES ($1,'Feedback test','x',$2,'UTC',true)`, s, "F"+s[:8]); err != nil {
			t.Fatal(err)
		}
	}
	as := func(site, q string, args ...interface{}) {
		tx, _ := db.Begin()
		_, _ = tx.Exec(`SELECT set_config('app.site_id',$1,true)`, site)
		if _, err := tx.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
		_ = tx.Commit()
	}
	as(siteA, `INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'fc','Cam','enc:x')`, siteA)
	ids := map[string]string{"ack": uuid.NewString(), "wrong": uuid.NewString(), "right": uuid.NewString(), "dismissed": uuid.NewString(), "none": uuid.NewString()}
	status := map[string]string{"ack": "ACKNOWLEDGED", "wrong": "NEW", "right": "NEW", "dismissed": "FALSE_POSITIVE", "none": "NEW"}
	for k, id := range ids {
		as(siteA, `INSERT INTO violations (id,site_id,camera_id,type,status,snapshot_path) VALUES ($1,$2,'fc','PPE',$3,$4)`, id, siteA, status[k], "x/"+k+".jpg")
	}
	repo := NewPostgresRepo(db)
	ctx := context.Background()
	now := time.Now().UTC()

	if _, err := repo.SetViolationFeedback(ctx, siteB, ids["wrong"], ports.FeedbackWrong, "", "op", now); !errors.Is(err, ports.ErrNotFound) {
		t.Fatalf("a verdict from another site must be refused, got %v", err)
	}
	if _, err := repo.SetViolationFeedback(ctx, siteA, ids["wrong"], ports.FeedbackWrong, "shadow", "op", now); err != nil {
		t.Fatal(err)
	}
	if _, err := repo.SetViolationFeedback(ctx, siteA, ids["right"], ports.FeedbackWrong, "", "op", now); err != nil {
		t.Fatal(err)
	}
	// Changing a verdict replaces it.
	if _, err := repo.SetViolationFeedback(ctx, siteA, ids["right"], ports.FeedbackCorrect, "", "op2", now); err != nil {
		t.Fatal(err)
	}
	fb, ok, err := repo.GetViolationFeedback(ctx, siteA, ids["right"])
	if err != nil || !ok || fb.Verdict != ports.FeedbackCorrect || fb.Actor != "op2" {
		t.Fatalf("verdict not replaced: %+v %v %v", fb, ok, err)
	}
	if _, ok, _ := repo.GetViolationFeedback(ctx, siteB, ids["right"]); ok {
		t.Fatal("site B must not read site A's verdict")
	}

	stats, err := repo.FeedbackSummary(ctx, siteA, time.Time{})
	if err != nil || len(stats) != 1 {
		t.Fatalf("summary: %+v %v", stats, err)
	}
	// right=correct, wrong=wrong, dismissed=wrong (derived). Acknowledged and untouched are not assumed correct.
	if s := stats[0]; s.Correct != 1 || s.Wrong != 2 || s.Reviewed != 3 || s.Total != 5 {
		t.Fatalf("summary counts wrong: %+v", s)
	}
	rows, err := repo.FeedbackExportRows(ctx, siteA, ports.FeedbackExportFilter{Limit: 100})
	if err != nil || len(rows) != 3 {
		t.Fatalf("export should hold the 3 reviewed alarms, got %d %v", len(rows), err)
	}
	sources := map[string]string{}
	for _, r := range rows {
		sources[r.ViolationID] = r.Source
	}
	if sources[ids["dismissed"]] != ports.FeedbackFromDismiss || sources[ids["wrong"]] != ports.FeedbackFromOperator {
		t.Fatalf("sources: %v", sources)
	}
	if other, _ := repo.FeedbackExportRows(ctx, siteB, ports.FeedbackExportFilter{Limit: 100}); len(other) != 0 {
		t.Fatalf("site B must export nothing, got %d", len(other))
	}
}
