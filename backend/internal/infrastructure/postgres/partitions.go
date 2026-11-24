package postgres

import (
	"context"
	"database/sql"
	"log"
	"time"
)

// PartitionMonthsAhead is how many future monthly events partitions are kept ready.
const PartitionMonthsAhead = 36

// EnsureEventPartitions creates any missing monthly events partitions through the
// ensure_event_partitions SQL function (migration 00011). It is idempotent and returns how many
// partitions it created.
func EnsureEventPartitions(ctx context.Context, db *sql.DB, monthsAhead int) (int, error) {
	var created int
	err := db.QueryRowContext(ctx, `SELECT ensure_event_partitions($1)`, monthsAhead).Scan(&created)
	return created, err
}

// RunPartitionMaintenance ensures partitions now and then every interval until ctx ends.
// Failures are logged and retried at the next tick; they never stop the service.
func RunPartitionMaintenance(ctx context.Context, db *sql.DB, interval time.Duration) {
	run := func() {
		cctx, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		n, err := EnsureEventPartitions(cctx, db, PartitionMonthsAhead)
		if err != nil {
			log.Printf("[Maintenance] event partition check failed: %v", err)
			return
		}
		if n > 0 {
			log.Printf("[Maintenance] created %d event partition(s)", n)
		}
	}
	run()
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			run()
		}
	}
}
