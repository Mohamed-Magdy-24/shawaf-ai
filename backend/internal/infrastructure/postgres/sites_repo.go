package postgres

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zonerule"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

var _ ports.SiteStore = (*DB)(nil)

func (d *DB) ListSites(ctx context.Context) ([]ports.SiteRecord, error) {
	rows, err := d.pool.QueryContext(ctx, `SELECT id, name, location, code, timezone, is_active FROM sites ORDER BY name`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []ports.SiteRecord
	for rows.Next() {
		var s ports.SiteRecord
		if err := rows.Scan(&s.ID, &s.Name, &s.Location, &s.Code, &s.Timezone, &s.IsActive); err != nil {
			continue
		}
		out = append(out, s)
	}
	return out, rows.Err()
}

func (d *DB) CreateSite(ctx context.Context, s ports.SiteRecord) error {
	_, err := d.pool.ExecContext(ctx, `INSERT INTO sites (id, name, location, code, timezone, is_active) VALUES ($1,$2,$3,$4,$5,true)`, s.ID, s.Name, s.Location, s.Code, s.Timezone)
	var pgErr *pq.Error
	if errors.As(err, &pgErr) && pgErr.Code == "23505" {
		return ports.ErrSiteCodeExists
	}
	if err != nil {
		return err
	}
	// Every site starts with its seeded roles and role settings; the
	// roles store also ensures them lazily, so a failure here never
	// leaves the site role-less.
	_ = d.WithSiteTx(ctx, s.ID, func(tx *sql.Tx) error {
		_, err := ensureSiteRolesTx(ctx, tx, s.ID)
		return err
	})
	return nil
}

func (d *DB) ListActiveSiteIDs(ctx context.Context) []string {
	var ids []string
	rows, err := d.pool.QueryContext(ctx, "SELECT id FROM sites WHERE is_active = true ORDER BY name")
	if err != nil {
		return ids
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	return ids
}

func (d *DB) SiteTimezone(ctx context.Context, siteID string) string {
	var tz sql.NullString
	if err := d.pool.QueryRowContext(ctx, `SELECT timezone FROM sites WHERE id = $1`, siteID).Scan(&tz); err != nil || !tz.Valid {
		return ""
	}
	return tz.String
}

func (d *DB) ListZones(ctx context.Context, siteID string) ([]ports.ZoneRow, error) {
	var out []ports.ZoneRow
	// zones is protected by row level security: read it inside a site-scoped transaction.
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT z.zone_id, z.site_id, z.camera_id, COALESCE(c.name, z.camera_id), z.name, z.polygon_geojson::text, z.risk_type,
				z.rule_mode, z.rule_label, z.active_days, z.active_from_min, z.active_to_min
				FROM zones z LEFT JOIN cameras c ON c.site_id = z.site_id AND c.camera_id = z.camera_id
				WHERE z.site_id = $1 ORDER BY c.name, z.name`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var z ports.ZoneRow
			var mode string
			if err := rows.Scan(&z.ID, &z.SiteID, &z.CameraID, &z.CameraName, &z.Name, &z.PolygonJSON, &z.RiskType,
				&mode, &z.Rule.Label, &z.Rule.Days, &z.Rule.FromMin, &z.Rule.ToMin); err != nil {
				return err
			}
			z.Rule.Name, z.Rule.Mode = z.Name, zonerule.Mode(mode)
			out = append(out, z)
		}
		return rows.Err()
	})
	return out, err
}

// SiteMetricCounts reads the counters inside a site-scoped transaction. Every table involved is
// protected by row level security, so a plain pool query would see no rows and report zeros that look real.
func (d *DB) SiteMetricCounts(ctx context.Context, siteID string) (map[string]int, error) {
	m := map[string]int{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var total, online, e24, active, acked, resolved, dismissed, fire, employees int
		// One pass over events instead of one scan per counter.
		err := tx.QueryRowContext(ctx, `
			SELECT
				(SELECT COUNT(*) FROM cameras WHERE site_id = $1),
				(SELECT COUNT(*) FROM camera_health WHERE site_id = $1 AND online = true),
				(SELECT COUNT(*) FROM employees WHERE site_id = $1 AND is_active = true),
				COUNT(*) FILTER (WHERE occurred_at >= NOW() - INTERVAL '24 hours'),
				COUNT(*) FILTER (WHERE state = 'NEW'),
				COUNT(*) FILTER (WHERE state = 'ACKNOWLEDGED'),
				COUNT(*) FILTER (WHERE state = 'RESOLVED'),
				COUNT(*) FILTER (WHERE state = 'DISMISSED'),
				COUNT(*) FILTER (WHERE severity = 'CRITICAL_FIRE' AND state IN ('NEW', 'ACKNOWLEDGED'))
			FROM events WHERE site_id = $1`, siteID).
			Scan(&total, &online, &employees, &e24, &active, &acked, &resolved, &dismissed, &fire)
		if err != nil {
			return err
		}
		m["total_cameras"], m["online_cameras"], m["active_employees"] = total, online, employees
		m["events_24h"], m["active_alerts"], m["acknowledged_alerts"] = e24, active, acked
		m["resolved_alerts"], m["dismissed_alerts"], m["critical_fire_alerts"] = resolved, dismissed, fire
		return nil
	})
	if err != nil {
		return nil, err
	}
	m["offline_cameras"] = m["total_cameras"] - m["online_cameras"]
	if m["offline_cameras"] < 0 {
		m["offline_cameras"] = 0
	}
	return m, nil
}

func (d *DB) ExportEventRows(ctx context.Context, siteID string) ([][]string, error) {
	var out [][]string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `
				SELECT event_id, site_id, camera_id, zone_id, event_type, severity, state, occurred_at, COALESCE(dismissed_reason, '')
				FROM events WHERE site_id = $1 ORDER BY occurred_at DESC LIMIT 1000`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var eid, sid, cid, zid, etype, sev, st, occ, reason string
			if err := rows.Scan(&eid, &sid, &cid, &zid, &etype, &sev, &st, &occ, &reason); err == nil {
				out = append(out, []string{eid, sid, cid, zid, etype, sev, st, occ, reason})
			}
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) ExportEmployeeRows(ctx context.Context, siteID string) ([][]string, error) {
	var out [][]string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `
				SELECT employee_id, site_id, full_name, department, source_type, is_active
				FROM employees WHERE site_id = $1 ORDER BY employee_id ASC`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var empid, sid, name, dept, stype string
			var active bool
			if err := rows.Scan(&empid, &sid, &name, &dept, &stype, &active); err != nil {
				return err
			}
			out = append(out, []string{empid, sid, name, dept, stype, fmt.Sprintf("%t", active)})
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) SiteName(ctx context.Context, siteID string) string {
	var name string
	if err := d.pool.QueryRowContext(ctx, "SELECT name FROM sites WHERE id = $1", siteID).Scan(&name); err != nil {
		return ""
	}
	return name
}
