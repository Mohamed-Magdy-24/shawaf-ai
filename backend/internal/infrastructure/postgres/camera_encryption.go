package postgres

import (
	"context"
	"database/sql"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"os"
)

// EncryptCameraInventory upgrades plaintext rows transactionally per site.
// Existing encrypted rows are authenticated with the current key before startup.
func EncryptCameraInventory(ctx context.Context, db *sql.DB) error {
	rows, e := db.QueryContext(ctx, `SELECT id FROM sites`)
	if e != nil {
		return e
	}
	var sites []string
	for rows.Next() {
		var id string
		if e = rows.Scan(&id); e != nil {
			rows.Close()
			return e
		}
		sites = append(sites, id)
	}
	rows.Close()
	for _, site := range sites {
		tx, e := db.BeginTx(ctx, nil)
		if e != nil {
			return e
		}
		_, e = tx.ExecContext(ctx, `SELECT set_config('app.site_id',$1,true)`, site)
		if e != nil {
			tx.Rollback()
			return e
		}
		rr, e := tx.QueryContext(ctx, `SELECT camera_id,rtsp_sub_url FROM cameras WHERE site_id=$1`, site)
		if e != nil {
			tx.Rollback()
			return e
		}
		type pair struct{ id, raw string }
		var values []pair
		for rr.Next() {
			var v pair
			if e = rr.Scan(&v.id, &v.raw); e != nil {
				rr.Close()
				tx.Rollback()
				return e
			}
			values = append(values, v)
		}
		rr.Close()
		for _, v := range values {
			enc, e := crypto.EncryptCameraURL(v.raw)
			if e != nil {
				tx.Rollback()
				return e
			}
			if _, e = crypto.DecryptCameraURL(enc); e != nil {
				tx.Rollback()
				return e
			}
			if _, e = tx.ExecContext(ctx, `UPDATE cameras SET rtsp_sub_url=$1 WHERE site_id=$2 AND camera_id=$3`, enc, site, v.id); e != nil {
				tx.Rollback()
				return e
			}
		}
		nr, e := tx.QueryContext(ctx, `SELECT nvr_id,username,encrypted_password FROM nvrs WHERE site_id=$1`, site)
		if e != nil {
			tx.Rollback()
			return e
		}
		type nvr struct{ id, user, password string }
		var nvrs []nvr
		for nr.Next() {
			var n nvr
			if e = nr.Scan(&n.id, &n.user, &n.password); e != nil {
				nr.Close()
				tx.Rollback()
				return e
			}
			nvrs = append(nvrs, n)
		}
		if e = nr.Err(); e != nil {
			nr.Close()
			tx.Rollback()
			return e
		}
		nr.Close()
		for _, n := range nvrs {
			enc, e := crypto.EncryptCameraURL(n.user)
			if e != nil {
				tx.Rollback()
				return e
			}
			if _, e = crypto.DecryptCameraURL(enc); e != nil {
				tx.Rollback()
				return e
			}
			if _, e = crypto.Decrypt(n.password, os.Getenv("EDGED_ENCRYPTION_KEY")); e != nil {
				tx.Rollback()
				return e
			}
			if _, e = tx.ExecContext(ctx, `UPDATE nvrs SET username=$1 WHERE site_id=$2 AND nvr_id=$3`, enc, site, n.id); e != nil {
				tx.Rollback()
				return e
			}
		}
		if e = tx.Commit(); e != nil {
			return e
		}
	}
	return nil
}
