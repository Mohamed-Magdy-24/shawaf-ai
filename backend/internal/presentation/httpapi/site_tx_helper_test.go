package httpapi

import (
	"context"
	"database/sql"
)

// withSiteTx (test helper) executes a transaction with app.site_id RLS context set
func (s *Server) withSiteTx(ctx context.Context, siteID string, fn func(tx *sql.Tx) error) error {
	tx, err := lastTestDB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if siteID != "" && siteID != "ALL" {
		if _, err := tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", siteID); err != nil {
			return err
		}
	}

	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}
