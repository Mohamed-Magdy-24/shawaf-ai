package ports

import (
	"context"
	"time"
)

// ProductionCounts is one accounting window of line counts, as reported by
// the counting core: raw cakes out of fryer/cooling, bags out of packing,
// cartons sealed, and the reject stream at the raw and packing stages.
// SKUMix holds cartons sealed per SKU label; BagsPerCarton carries
// optional per-SKU overrides of the factory bags-per-carton table. Counts
// only: no person, track or identity is ever stored here.
type ProductionCounts struct {
	WindowStart    time.Time
	WindowEnd      time.Time
	RawCakes       int
	RawRejects     int
	Bags           int
	PackingRejects int
	CartonsSealed  int
	SKUMix         map[string]int
	BagsPerCarton  map[string]int
}

// ProductionStore keeps production count windows inside the tenant scope.
type ProductionStore interface {
	// RecordProductionSnapshot stores one window. Re-reporting the same
	// window replaces it, so a worker retry never double-counts.
	RecordProductionSnapshot(ctx context.Context, siteID string, c ProductionCounts) error
	// ProductionSnapshots lists the windows starting in [from, to), oldest
	// first, and the site's timezone name.
	ProductionSnapshots(ctx context.Context, siteID string, from, to time.Time) ([]ProductionCounts, string, error)
}
