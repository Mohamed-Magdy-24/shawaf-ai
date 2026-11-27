package ports

import "context"

// Shift is a daily work period of a site. Minutes count from local midnight; EndMin <= StartMin means it ends the next day.
type Shift struct {
	ID       string
	Name     string
	StartMin int
	EndMin   int
}

// ShiftStore keeps a site's shifts inside its tenant scope.
type ShiftStore interface {
	ListShifts(ctx context.Context, siteID string) ([]Shift, error)
	// ReplaceShifts swaps the whole list in one transaction.
	ReplaceShifts(ctx context.Context, siteID string, shifts []Shift) error
}
