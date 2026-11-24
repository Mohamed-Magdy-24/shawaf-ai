package postgres

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"testing"
	"time"

	_ "github.com/lib/pq"
)

func TestEnsureEventPartitionsIsIdempotentAndReachesFarFuture(t *testing.T) {
	dsn := os.Getenv("POSTGRES_DSN")
	if dsn == "" {
		t.Skip("POSTGRES_DSN not set")
	}
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	ctx := context.Background()
	if _, err := EnsureEventPartitions(ctx, db, PartitionMonthsAhead); err != nil {
		t.Fatalf("first run: %v", err)
	}
	n, err := EnsureEventPartitions(ctx, db, PartitionMonthsAhead)
	if err != nil || n != 0 {
		t.Fatalf("second run must create nothing: n=%d err=%v", n, err)
	}
	last := time.Now().UTC().AddDate(0, PartitionMonthsAhead, 0)
	name := fmt.Sprintf("events_%04d_%02d", last.Year(), int(last.Month()))
	var exists bool
	if err := db.QueryRow(`SELECT to_regclass('public.' || $1) IS NOT NULL`, name).Scan(&exists); err != nil || !exists {
		t.Fatalf("partition %s missing (err=%v)", name, err)
	}
	if _, err := EnsureEventPartitions(ctx, db, 0); err == nil {
		t.Fatal("invalid range must be rejected")
	}
}
