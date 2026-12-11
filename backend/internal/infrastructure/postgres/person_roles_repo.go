package postgres

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"sort"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

var _ ports.PersonRoleStore = (*DB)(nil)

// Role-based rules store (migration 00040, spec ROLE_BASED_RULES). Every
// method runs inside the site's tenant scope; cross-site role assignment
// is impossible by construction because both rows are read and written
// under the same app.site_id RLS context.

const personRoleColumns = `id::text, site_id::text, name, description, is_system,
	default_access, default_mask_required, default_hairnet_required,
	dwell_limit_min, sort_order,
	(SELECT COUNT(*) FROM persons p WHERE p.role_id = person_roles.id),
	created_at, updated_at`

func scanPersonRole(sc rowScanner) (ports.PersonRole, error) {
	var r ports.PersonRole
	var dwell sql.NullInt64
	err := sc.Scan(&r.ID, &r.SiteID, &r.Name, &r.Description, &r.IsSystem,
		&r.DefaultAccess, &r.DefaultMaskRequired, &r.DefaultHairnetRequired,
		&dwell, &r.SortOrder, &r.AssignedCount, &r.CreatedAt, &r.UpdatedAt)
	if dwell.Valid {
		v := int(dwell.Int64)
		r.DwellLimitMin = &v
	}
	return r, err
}

// ensureSiteRolesTx seeds Worker/Management/Visitor and the settings row
// when the site has none. The migration seeds existing sites and site
// creation seeds new ones; this lazy ensure covers any other path so a
// site is never role-less. It reports whether the site exists.
func ensureSiteRolesTx(ctx context.Context, tx *sql.Tx, siteID string) (bool, error) {
	var one int
	err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one)
	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO person_roles
		(site_id, name, description, is_system, default_access,
		 default_mask_required, default_hairnet_required, dwell_limit_min, sort_order)
		SELECT $1, seed.name, seed.description, seed.is_system, seed.default_access,
			seed.mask_required, seed.hairnet_required, seed.dwell_limit_min, seed.sort_order
		FROM (VALUES
			('Worker', 'Restricted to assigned places; PPE where the place requires it.', true, 'denied', true, true, NULL::integer, 0),
			('Management', 'Not restricted by place; no PPE requirement by default.', true, 'allowed', false, false, NULL::integer, 1),
			('Visitor', 'Applied during a marked visit window.', false, 'denied', true, true, NULL::integer, 2)
		) AS seed(name, description, is_system, default_access, mask_required, hairnet_required, dwell_limit_min, sort_order)
		ON CONFLICT DO NOTHING`, siteID); err != nil {
		return false, err
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO site_role_settings (site_id, mode, visitor_role_id)
		VALUES ($1, 'off', (SELECT id FROM person_roles WHERE site_id=$1 AND lower(name)='visitor'))
		ON CONFLICT (site_id) DO NOTHING`, siteID); err != nil {
		return false, err
	}
	return true, nil
}

// workerRoleIDTx resolves the site's seeded Worker role — the enrollment
// default. The seed is a system role and cannot be deleted, but the
// operator may have renamed it; fall back to the lowest sort_order
// system role, then to any role, so enrollment never wedges.
func workerRoleIDTx(ctx context.Context, tx *sql.Tx, siteID string) (string, error) {
	var id string
	err := tx.QueryRowContext(ctx, `SELECT id::text FROM person_roles
		WHERE site_id=$1 ORDER BY (lower(name)='worker') DESC, is_system DESC, sort_order, name
		LIMIT 1`, siteID).Scan(&id)
	if err == sql.ErrNoRows {
		return "", ports.ErrNotFound
	}
	return id, err
}

func (d *DB) ListPersonRoles(ctx context.Context, siteID string) ([]ports.PersonRole, error) {
	out := []ports.PersonRole{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		exists, err := ensureSiteRolesTx(ctx, tx, siteID)
		if err != nil {
			return err
		}
		if !exists {
			return ports.ErrNotFound
		}
		rows, err := tx.QueryContext(ctx, `SELECT `+personRoleColumns+`
			FROM person_roles WHERE site_id=$1 ORDER BY sort_order, name`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			r, err := scanPersonRole(rows)
			if err != nil {
				return err
			}
			out = append(out, r)
		}
		return rows.Err()
	})
	return out, err
}

func findPersonRoleTx(ctx context.Context, tx *sql.Tx, siteID, roleID string) (ports.PersonRole, error) {
	r, err := scanPersonRole(tx.QueryRowContext(ctx, `SELECT `+personRoleColumns+`
		FROM person_roles WHERE site_id=$1 AND id=$2`, siteID, roleID))
	if err == sql.ErrNoRows {
		return ports.PersonRole{}, ports.ErrNotFound
	}
	return r, err
}

func isRoleNameViolation(err error) bool {
	var pqErr *pq.Error
	return errors.As(err, &pqErr) && pqErr.Code == "23505" && pqErr.Constraint == "uq_person_roles_site_name"
}

func (d *DB) CreatePersonRole(ctx context.Context, siteID string, role ports.PersonRole) (ports.PersonRole, error) {
	var out ports.PersonRole
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		exists, err := ensureSiteRolesTx(ctx, tx, siteID)
		if err != nil {
			return err
		}
		if !exists {
			return ports.ErrNotFound
		}
		var dwell interface{}
		if role.DwellLimitMin != nil {
			dwell = *role.DwellLimitMin
		}
		var roleID string
		err = tx.QueryRowContext(ctx, `INSERT INTO person_roles
			(site_id, name, description, is_system, default_access,
			 default_mask_required, default_hairnet_required, dwell_limit_min, sort_order)
			VALUES ($1,$2,$3,false,$4,$5,$6,$7,$8) RETURNING id::text`,
			siteID, role.Name, role.Description, role.DefaultAccess,
			role.DefaultMaskRequired, role.DefaultHairnetRequired, dwell, role.SortOrder).Scan(&roleID)
		if isRoleNameViolation(err) {
			return ports.ErrRoleExists
		}
		if err != nil {
			return err
		}
		out, err = findPersonRoleTx(ctx, tx, siteID, roleID)
		return err
	})
	return out, err
}

func (d *DB) UpdatePersonRole(ctx context.Context, siteID, roleID string, patch ports.PersonRolePatch) (ports.PersonRole, error) {
	var out ports.PersonRole
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		current, err := findPersonRoleTx(ctx, tx, siteID, roleID)
		if err != nil {
			return err
		}
		if patch.Name != nil {
			current.Name = *patch.Name
		}
		if patch.Description != nil {
			current.Description = *patch.Description
		}
		if patch.DefaultAccess != nil {
			current.DefaultAccess = *patch.DefaultAccess
		}
		if patch.DefaultMaskRequired != nil {
			current.DefaultMaskRequired = *patch.DefaultMaskRequired
		}
		if patch.DefaultHairnetRequired != nil {
			current.DefaultHairnetRequired = *patch.DefaultHairnetRequired
		}
		if patch.DwellLimitMin != nil {
			current.DwellLimitMin = *patch.DwellLimitMin
		}
		if patch.SortOrder != nil {
			current.SortOrder = *patch.SortOrder
		}
		var dwell interface{}
		if current.DwellLimitMin != nil {
			dwell = *current.DwellLimitMin
		}
		_, err = tx.ExecContext(ctx, `UPDATE person_roles SET
			name=$3, description=$4, default_access=$5, default_mask_required=$6,
			default_hairnet_required=$7, dwell_limit_min=$8, sort_order=$9, updated_at=now()
			WHERE site_id=$1 AND id=$2`,
			siteID, roleID, current.Name, current.Description, current.DefaultAccess,
			current.DefaultMaskRequired, current.DefaultHairnetRequired, dwell, current.SortOrder)
		if isRoleNameViolation(err) {
			return ports.ErrRoleExists
		}
		if err != nil {
			return err
		}
		out, err = findPersonRoleTx(ctx, tx, siteID, roleID)
		return err
	})
	return out, err
}

func (d *DB) DeletePersonRole(ctx context.Context, siteID, roleID string) (ports.PersonRole, error) {
	var out ports.PersonRole
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		role, err := findPersonRoleTx(ctx, tx, siteID, roleID)
		if err != nil {
			return err
		}
		var activeVisits int
		if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM visits v
			JOIN site_role_settings s ON s.site_id = v.site_id AND s.visitor_role_id = $2
			WHERE v.site_id=$1 AND v.status='active' AND v.valid_until > now()`,
			siteID, roleID).Scan(&activeVisits); err != nil {
			return err
		}
		if role.IsSystem || role.AssignedCount > 0 || activeVisits > 0 {
			return &ports.RoleInUseError{System: role.IsSystem, Persons: role.AssignedCount, ActiveVisits: activeVisits}
		}
		// Matrix rules cascade with the role; the settings visitor pointer
		// is SET NULL by its FK, which disables mark-as-visit until the
		// operator designates a visitor role again.
		if _, err := tx.ExecContext(ctx, `DELETE FROM person_roles WHERE site_id=$1 AND id=$2`,
			siteID, roleID); err != nil {
			return err
		}
		out = role
		return nil
	})
	return out, err
}

const roleZoneRuleColumns = `id::text, role_id::text, COALESCE(zone_id, ''), COALESCE(zone_type, ''),
	access, mask_required, hairnet_required, dwell_limit_min, schedule`

func scanRoleZoneRule(sc rowScanner) (ports.RoleZoneRule, error) {
	var r ports.RoleZoneRule
	var access sql.NullString
	var mask, hairnet sql.NullBool
	var dwell sql.NullInt64
	var schedule []byte
	err := sc.Scan(&r.ID, &r.RoleID, &r.ZoneID, &r.ZoneType,
		&access, &mask, &hairnet, &dwell, &schedule)
	if err != nil {
		return r, err
	}
	if access.Valid {
		r.Access = &access.String
	}
	if mask.Valid {
		r.MaskRequired = &mask.Bool
	}
	if hairnet.Valid {
		r.HairnetRequired = &hairnet.Bool
	}
	if dwell.Valid {
		v := int(dwell.Int64)
		r.DwellLimitMin = &v
	}
	if len(schedule) > 0 {
		var windows []struct {
			Days     []int `json:"days"`
			StartMin int   `json:"start_min"`
			EndMin   int   `json:"end_min"`
		}
		if err := json.Unmarshal(schedule, &windows); err == nil {
			for _, w := range windows {
				r.Schedule = append(r.Schedule, ports.ZoneScheduleWindow{
					Days: w.Days, StartMin: w.StartMin, EndMin: w.EndMin})
			}
		}
	}
	return r, nil
}

func listRoleRulesTx(ctx context.Context, tx *sql.Tx, siteID, roleID string) ([]ports.RoleZoneRule, error) {
	out := []ports.RoleZoneRule{}
	rows, err := tx.QueryContext(ctx, `SELECT `+roleZoneRuleColumns+`
		FROM role_zone_rules WHERE site_id=$1 AND role_id=$2
		ORDER BY zone_type NULLS LAST, zone_id NULLS LAST`, siteID, roleID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		r, err := scanRoleZoneRule(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

func (d *DB) RoleRules(ctx context.Context, siteID, roleID string) ([]ports.RoleZoneRule, error) {
	var out []ports.RoleZoneRule
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if _, err := findPersonRoleTx(ctx, tx, siteID, roleID); err != nil {
			return err
		}
		var err error
		out, err = listRoleRulesTx(ctx, tx, siteID, roleID)
		return err
	})
	return out, err
}

func (d *DB) ReplaceRoleRules(ctx context.Context, siteID, roleID string, rules []ports.RoleZoneRule) ([]ports.RoleZoneRule, error) {
	var out []ports.RoleZoneRule
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if _, err := findPersonRoleTx(ctx, tx, siteID, roleID); err != nil {
			return err
		}
		// Every specific-zone cell must name a zone that exists in the
		// site: a dangling rule must never reach the worker.
		for _, r := range rules {
			if r.ZoneID == "" {
				continue
			}
			var one int
			err := tx.QueryRowContext(ctx, `SELECT 1 FROM floor_zones WHERE site_id=$1 AND zone_id=$2`,
				siteID, r.ZoneID).Scan(&one)
			if err == sql.ErrNoRows {
				return ports.ErrNotFound
			}
			if err != nil {
				return err
			}
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM role_zone_rules WHERE site_id=$1 AND role_id=$2`,
			siteID, roleID); err != nil {
			return err
		}
		for _, r := range rules {
			var zoneID, zoneType, access, mask, hairnet, dwell, schedule interface{}
			if r.ZoneID != "" {
				zoneID = r.ZoneID
			}
			if r.ZoneType != "" {
				zoneType = r.ZoneType
			}
			if r.Access != nil {
				access = *r.Access
			}
			if r.MaskRequired != nil {
				mask = *r.MaskRequired
			}
			if r.HairnetRequired != nil {
				hairnet = *r.HairnetRequired
			}
			if r.DwellLimitMin != nil {
				dwell = *r.DwellLimitMin
			}
			if r.Schedule != nil {
				windows := make([]map[string]interface{}, 0, len(r.Schedule))
				for _, w := range r.Schedule {
					win := map[string]interface{}{"start_min": w.StartMin, "end_min": w.EndMin}
					if w.Days != nil {
						win["days"] = w.Days
					}
					windows = append(windows, win)
				}
				raw, err := json.Marshal(windows)
				if err != nil {
					return err
				}
				schedule = raw
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO role_zone_rules
				(site_id, role_id, zone_id, zone_type, access, mask_required,
				 hairnet_required, dwell_limit_min, schedule)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
				siteID, roleID, zoneID, zoneType, access, mask, hairnet, dwell, schedule); err != nil {
				return err
			}
		}
		var err error
		out, err = listRoleRulesTx(ctx, tx, siteID, roleID)
		return err
	})
	return out, err
}

func scanRoleSettings(sc rowScanner) (ports.SiteRoleSettings, error) {
	var s ports.SiteRoleSettings
	var visitor sql.NullString
	var severity []byte
	err := sc.Scan(&s.SiteID, &s.Mode, &visitor, &severity, &s.UpdatedBy, &s.UpdatedAt)
	if err != nil {
		return s, err
	}
	s.VisitorRoleID = visitor.String
	if len(severity) > 0 {
		_ = json.Unmarshal(severity, &s.SeverityByZoneType)
	}
	return s, nil
}

const roleSettingsColumns = `site_id::text, mode, visitor_role_id::text,
	severity_by_zone_type, updated_by, updated_at`

func (d *DB) RoleSettings(ctx context.Context, siteID string) (ports.SiteRoleSettings, error) {
	var out ports.SiteRoleSettings
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		exists, err := ensureSiteRolesTx(ctx, tx, siteID)
		if err != nil {
			return err
		}
		if !exists {
			return ports.ErrNotFound
		}
		out, err = scanRoleSettings(tx.QueryRowContext(ctx,
			`SELECT `+roleSettingsColumns+` FROM site_role_settings WHERE site_id=$1`, siteID))
		return err
	})
	return out, err
}

func (d *DB) UpdateRoleSettings(ctx context.Context, siteID string, settings ports.SiteRoleSettings, updatedBy string) (ports.SiteRoleSettings, error) {
	var out ports.SiteRoleSettings
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		exists, err := ensureSiteRolesTx(ctx, tx, siteID)
		if err != nil {
			return err
		}
		if !exists {
			return ports.ErrNotFound
		}
		var visitor interface{}
		if settings.VisitorRoleID != "" {
			if _, err := findPersonRoleTx(ctx, tx, siteID, settings.VisitorRoleID); err != nil {
				return err
			}
			visitor = settings.VisitorRoleID
		}
		var severity interface{}
		if settings.SeverityByZoneType != nil {
			raw, err := json.Marshal(settings.SeverityByZoneType)
			if err != nil {
				return err
			}
			severity = raw
		}
		out, err = scanRoleSettings(tx.QueryRowContext(ctx, `UPDATE site_role_settings
			SET mode=$2, visitor_role_id=$3, severity_by_zone_type=$4,
				updated_by=$5, updated_at=now()
			WHERE site_id=$1 RETURNING `+roleSettingsColumns,
			siteID, settings.Mode, visitor, severity, updatedBy))
		return err
	})
	return out, err
}

func (d *DB) AssignPersonRole(ctx context.Context, siteID, personID, roleID string) (string, error) {
	var previous string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if _, err := findPersonRoleTx(ctx, tx, siteID, roleID); err != nil {
			return err
		}
		err := tx.QueryRowContext(ctx, `SELECT role_id::text FROM persons
			WHERE site_id=$1 AND id=$2 FOR UPDATE`, siteID, personID).Scan(&previous)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `UPDATE persons SET role_id=$3, updated_at=now()
			WHERE site_id=$1 AND id=$2`, siteID, personID, roleID)
		return err
	})
	return previous, err
}

const unknownAlertColumns = `id::text, site_id::text, episode_key,
	COALESCE(zone_id, ''), zone_name, zone_type, camera_id, camera_name,
	severity, identity_status, ppe_observations, snapshot_path, clip_path,
	embedding_enc IS NOT NULL, COALESCE(embedding_enc, ''),
	first_seen_at, last_seen_at, sighting_count, status,
	COALESCE(resolved_person_id::text, ''), COALESCE(resolved_visit_id::text, ''),
	COALESCE(dismiss_reason, ''), COALESCE(resolved_by, ''), resolved_at,
	rules_version, created_at, updated_at`

func scanUnknownAlert(sc rowScanner) (ports.UnknownAlert, error) {
	var a ports.UnknownAlert
	var ppe []byte
	var resolvedAt sql.NullTime
	err := sc.Scan(&a.ID, &a.SiteID, &a.EpisodeKey, &a.ZoneID, &a.ZoneName,
		&a.ZoneType, &a.CameraID, &a.CameraName, &a.Severity, &a.IdentityStatus,
		&ppe, &a.SnapshotPath, &a.ClipPath, &a.HasEmbedding, &a.EmbeddingEnc,
		&a.FirstSeenAt, &a.LastSeenAt, &a.SightingCount, &a.Status,
		&a.ResolvedPersonID, &a.ResolvedVisitID, &a.DismissReason, &a.ResolvedBy,
		&resolvedAt, &a.RulesVersion, &a.CreatedAt, &a.UpdatedAt)
	if err != nil {
		return a, err
	}
	if len(ppe) > 0 {
		_ = json.Unmarshal(ppe, &a.PPEObservations)
	}
	if a.PPEObservations == nil {
		a.PPEObservations = map[string]interface{}{}
	}
	if resolvedAt.Valid {
		a.ResolvedAt = &resolvedAt.Time
	}
	return a, nil
}

func findUnknownAlertTx(ctx context.Context, tx *sql.Tx, siteID, alertID string, forUpdate bool) (ports.UnknownAlert, error) {
	q := `SELECT ` + unknownAlertColumns + ` FROM unknown_alerts WHERE site_id=$1 AND id=$2`
	if forUpdate {
		q += ` FOR UPDATE`
	}
	a, err := scanUnknownAlert(tx.QueryRowContext(ctx, q, siteID, alertID))
	if err == sql.ErrNoRows {
		return ports.UnknownAlert{}, ports.ErrNotFound
	}
	return a, err
}

func (d *DB) UpsertUnknownAlert(ctx context.Context, siteID string, alert ports.UnknownAlert) (ports.UnknownAlert, bool, error) {
	var out ports.UnknownAlert
	created := false
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		ppe, err := json.Marshal(alert.PPEObservations)
		if err != nil {
			return err
		}
		var zoneID, embedding interface{}
		if alert.ZoneID != "" {
			zoneID = alert.ZoneID
		}
		if alert.EmbeddingEnc != "" {
			embedding = alert.EmbeddingEnc
		}
		// Idempotent by episode key. A re-sighting of a pending alert
		// refreshes last-seen/count/evidence; a resolved alert is never
		// reopened or mutated by a late retry (the WHERE on the conflict
		// update), and the final SELECT returns whatever stands.
		res, err := tx.ExecContext(ctx, `INSERT INTO unknown_alerts
			(site_id, episode_key, zone_id, zone_name, zone_type, camera_id,
			 camera_name, severity, identity_status, ppe_observations,
			 snapshot_path, clip_path, embedding_enc, first_seen_at,
			 last_seen_at, sighting_count, rules_version)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17)
			ON CONFLICT (site_id, episode_key) DO UPDATE SET
				last_seen_at = GREATEST(unknown_alerts.last_seen_at, EXCLUDED.last_seen_at),
				sighting_count = EXCLUDED.sighting_count,
				severity = EXCLUDED.severity,
				ppe_observations = EXCLUDED.ppe_observations,
				snapshot_path = CASE WHEN EXCLUDED.snapshot_path <> ''
					THEN EXCLUDED.snapshot_path ELSE unknown_alerts.snapshot_path END,
				clip_path = CASE WHEN EXCLUDED.clip_path <> ''
					THEN EXCLUDED.clip_path ELSE unknown_alerts.clip_path END,
				embedding_enc = COALESCE(EXCLUDED.embedding_enc, unknown_alerts.embedding_enc),
				rules_version = EXCLUDED.rules_version,
				updated_at = now()
			WHERE unknown_alerts.status = 'pending'`,
			siteID, alert.EpisodeKey, zoneID, alert.ZoneName, alert.ZoneType,
			alert.CameraID, alert.CameraName, alert.Severity, alert.IdentityStatus,
			ppe, alert.SnapshotPath, alert.ClipPath, embedding,
			alert.FirstSeenAt, alert.LastSeenAt, alert.SightingCount, alert.RulesVersion)
		if err != nil {
			return err
		}
		// RowsAffected is 1 for both insert and update; created is
		// distinguished by whether first_seen_at equals the stored row's
		// creation moment, which the caller does not need precisely —
		// report created only when the stored first_seen_at matches the
		// incoming one and sighting_count is the incoming count.
		_ = res
		out, err = scanUnknownAlert(tx.QueryRowContext(ctx,
			`SELECT `+unknownAlertColumns+` FROM unknown_alerts
			 WHERE site_id=$1 AND episode_key=$2`, siteID, alert.EpisodeKey))
		if err != nil {
			return err
		}
		created = out.FirstSeenAt.Equal(alert.FirstSeenAt) &&
			out.SightingCount == alert.SightingCount && out.Status == ports.AlertPending
		return nil
	})
	return out, created, err
}

func (d *DB) ListUnknownAlerts(ctx context.Context, siteID string, filter ports.UnknownAlertFilter) ([]ports.UnknownAlert, error) {
	out := []ports.UnknownAlert{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		limit := filter.Limit
		if limit <= 0 || limit > 500 {
			limit = 200
		}
		rows, err := tx.QueryContext(ctx, `SELECT `+unknownAlertColumns+`
			FROM unknown_alerts WHERE site_id=$1
				AND ($2 = '' OR status = $2)
				AND ($3 = '' OR severity = $3)
				AND ($4 = '' OR identity_status = $4)
			ORDER BY (status = 'pending') DESC,
				CASE severity WHEN 'critical' THEN 0 WHEN 'elevated' THEN 1 ELSE 2 END,
				first_seen_at DESC
			LIMIT $5`, siteID, filter.Status, filter.Severity, filter.IdentityStatus, limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			a, err := scanUnknownAlert(rows)
			if err != nil {
				return err
			}
			out = append(out, a)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) FindUnknownAlert(ctx context.Context, siteID, alertID string) (ports.UnknownAlert, error) {
	var out ports.UnknownAlert
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var err error
		out, err = findUnknownAlertTx(ctx, tx, siteID, alertID, false)
		return err
	})
	return out, err
}

// insertPersonTx is the shared enrollment insert: role resolution (empty
// means the seeded Worker role) plus the business-id uniqueness contract.
func insertPersonTx(ctx context.Context, tx *sql.Tx, siteID string, p ports.Person, embeddingEnc string) (ports.Person, error) {
	roleID := p.RoleID
	if roleID == "" {
		var err error
		roleID, err = workerRoleIDTx(ctx, tx, siteID)
		if err != nil {
			return ports.Person{}, err
		}
	} else if _, err := findPersonRoleTx(ctx, tx, siteID, roleID); err != nil {
		return ports.Person{}, err
	}
	var emb interface{}
	if embeddingEnc != "" {
		emb = embeddingEnc
	}
	var personID string
	err := tx.QueryRowContext(ctx, `INSERT INTO persons
		(site_id, business_id, full_name, face_embedding_enc, enrolled_by, role_id)
		VALUES ($1,$2,$3,$4,$5,$6) RETURNING id::text`,
		siteID, p.BusinessID, p.FullName, emb, p.EnrolledBy, roleID).Scan(&personID)
	if isUniqueViolation(err, "uq_persons_site_business") {
		return ports.Person{}, ports.ErrPersonExists
	}
	if err != nil {
		return ports.Person{}, err
	}
	return scanPerson(tx.QueryRowContext(ctx, `SELECT `+personColumns+`
		FROM persons WHERE site_id=$1 AND id=$2`, siteID, personID))
}

func (d *DB) ResolveUnknownAlertEnroll(ctx context.Context, siteID, alertID string, person ports.Person, embeddingEnc, resolvedBy string) (ports.Person, ports.UnknownAlert, error) {
	var outPerson ports.Person
	var outAlert ports.UnknownAlert
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		alert, err := findUnknownAlertTx(ctx, tx, siteID, alertID, true)
		if err != nil {
			return err
		}
		if alert.Status != ports.AlertPending {
			return &ports.AlertResolvedError{Status: alert.Status}
		}
		// The alert's sealed embedding becomes the enrollment embedding
		// when the operator did not supply a fresher one.
		if embeddingEnc == "" {
			embeddingEnc = alert.EmbeddingEnc
		}
		outPerson, err = insertPersonTx(ctx, tx, siteID, person, embeddingEnc)
		if err != nil {
			return err
		}
		outAlert, err = scanUnknownAlert(tx.QueryRowContext(ctx, `UPDATE unknown_alerts
			SET status='enrolled', resolved_person_id=$3, resolved_by=$4,
				resolved_at=now(), embedding_enc=NULL, updated_at=now()
			WHERE site_id=$1 AND id=$2 RETURNING `+unknownAlertColumns,
			siteID, alertID, outPerson.ID, resolvedBy))
		return err
	})
	return outPerson, outAlert, err
}

const visitColumns = `id::text, site_id::text, visitor_name,
	COALESCE(host_person_id::text, ''), host_name, purpose,
	valid_from, valid_until, allowed_zone_ids, status,
	embedding_enc IS NOT NULL, COALESCE(embedding_enc, ''),
	COALESCE(origin_alert_id::text, ''), created_by, created_at, updated_at`

func scanVisit(sc rowScanner) (ports.Visit, error) {
	var v ports.Visit
	var allowed []byte
	err := sc.Scan(&v.ID, &v.SiteID, &v.VisitorName, &v.HostPersonID,
		&v.HostName, &v.Purpose, &v.ValidFrom, &v.ValidUntil, &allowed,
		&v.Status, &v.HasEmbedding, &v.EmbeddingEnc, &v.OriginAlertID,
		&v.CreatedBy, &v.CreatedAt, &v.UpdatedAt)
	if err != nil {
		return v, err
	}
	if len(allowed) > 0 {
		_ = json.Unmarshal(allowed, &v.AllowedZoneIDs)
	}
	return v, nil
}

func insertVisitTx(ctx context.Context, tx *sql.Tx, siteID string, visit ports.Visit, embeddingEnc string) (ports.Visit, error) {
	var host, allowed, embedding, origin interface{}
	if visit.HostPersonID != "" {
		var one int
		err := tx.QueryRowContext(ctx, `SELECT 1 FROM persons WHERE site_id=$1 AND id=$2`,
			siteID, visit.HostPersonID).Scan(&one)
		if err == sql.ErrNoRows {
			return ports.Visit{}, ports.ErrNotFound
		}
		if err != nil {
			return ports.Visit{}, err
		}
		host = visit.HostPersonID
	}
	if visit.AllowedZoneIDs != nil {
		raw, err := json.Marshal(visit.AllowedZoneIDs)
		if err != nil {
			return ports.Visit{}, err
		}
		allowed = raw
	}
	var embeddingExpires interface{}
	if embeddingEnc != "" {
		embedding = embeddingEnc
		embeddingExpires = visit.ValidUntil
	}
	if visit.OriginAlertID != "" {
		origin = visit.OriginAlertID
	}
	return scanVisit(tx.QueryRowContext(ctx, `INSERT INTO visits
		(site_id, visitor_name, host_person_id, host_name, purpose,
		 valid_from, valid_until, allowed_zone_ids, status,
		 embedding_enc, embedding_expires_at, origin_alert_id, created_by)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,'active',$9,$10,$11,$12)
		RETURNING `+visitColumns,
		siteID, visit.VisitorName, host, visit.HostName, visit.Purpose,
		visit.ValidFrom, visit.ValidUntil, allowed, embedding,
		embeddingExpires, origin, visit.CreatedBy))
}

func (d *DB) ResolveUnknownAlertVisit(ctx context.Context, siteID, alertID string, visit ports.Visit, resolvedBy string) (ports.Visit, ports.UnknownAlert, error) {
	var outVisit ports.Visit
	var outAlert ports.UnknownAlert
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		alert, err := findUnknownAlertTx(ctx, tx, siteID, alertID, true)
		if err != nil {
			return err
		}
		if alert.Status != ports.AlertPending {
			return &ports.AlertResolvedError{Status: alert.Status}
		}
		visit.OriginAlertID = alertID
		outVisit, err = insertVisitTx(ctx, tx, siteID, visit, alert.EmbeddingEnc)
		if err != nil {
			return err
		}
		outAlert, err = scanUnknownAlert(tx.QueryRowContext(ctx, `UPDATE unknown_alerts
			SET status='visit', resolved_visit_id=$3, resolved_by=$4,
				resolved_at=now(), embedding_enc=NULL, updated_at=now()
			WHERE site_id=$1 AND id=$2 RETURNING `+unknownAlertColumns,
			siteID, alertID, outVisit.ID, resolvedBy))
		return err
	})
	return outVisit, outAlert, err
}

func (d *DB) DismissUnknownAlert(ctx context.Context, siteID, alertID, reason, resolvedBy string) (ports.UnknownAlert, error) {
	var out ports.UnknownAlert
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		alert, err := findUnknownAlertTx(ctx, tx, siteID, alertID, true)
		if err != nil {
			return err
		}
		if alert.Status != ports.AlertPending {
			return &ports.AlertResolvedError{Status: alert.Status}
		}
		out, err = scanUnknownAlert(tx.QueryRowContext(ctx, `UPDATE unknown_alerts
			SET status='dismissed', dismiss_reason=$3, resolved_by=$4,
				resolved_at=now(), embedding_enc=NULL, updated_at=now()
			WHERE site_id=$1 AND id=$2 RETURNING `+unknownAlertColumns,
			siteID, alertID, reason, resolvedBy))
		return err
	})
	return out, err
}

func (d *DB) AutoCancelUnknownAlert(ctx context.Context, siteID, episodeKey string) (bool, error) {
	cancelled := false
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE unknown_alerts
			SET status='auto_cancelled', dismiss_reason='identified_later',
				resolved_at=now(), embedding_enc=NULL, updated_at=now()
			WHERE site_id=$1 AND episode_key=$2 AND status='pending'`,
			siteID, episodeKey)
		if err != nil {
			return err
		}
		n, _ := res.RowsAffected()
		cancelled = n > 0
		return nil
	})
	return cancelled, err
}

func (d *DB) ListVisits(ctx context.Context, siteID string) ([]ports.Visit, error) {
	out := []ports.Visit{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT `+visitColumns+`
			FROM visits WHERE site_id=$1
			ORDER BY (status='active') DESC, valid_from DESC
			LIMIT 500`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			v, err := scanVisit(rows)
			if err != nil {
				return err
			}
			out = append(out, v)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) CreateVisit(ctx context.Context, siteID string, visit ports.Visit, embeddingEnc string) (ports.Visit, error) {
	var out ports.Visit
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		exists, err := ensureSiteRolesTx(ctx, tx, siteID)
		if err != nil {
			return err
		}
		if !exists {
			return ports.ErrNotFound
		}
		out, err = insertVisitTx(ctx, tx, siteID, visit, embeddingEnc)
		return err
	})
	return out, err
}

func (d *DB) EndVisit(ctx context.Context, siteID, visitID string) (ports.Visit, error) {
	var out ports.Visit
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var err error
		out, err = scanVisit(tx.QueryRowContext(ctx, `UPDATE visits
			SET status=CASE WHEN status='active' THEN 'ended' ELSE status END,
				embedding_enc=NULL, embedding_expires_at=NULL, updated_at=now()
			WHERE site_id=$1 AND id=$2 RETURNING `+visitColumns, siteID, visitID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		return err
	})
	return out, err
}

func (d *DB) ExpireVisits(ctx context.Context, siteID string, now time.Time) ([]ports.Visit, error) {
	out := []ports.Visit{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `UPDATE visits
			SET status='expired', embedding_enc=NULL,
				embedding_expires_at=NULL, updated_at=now()
			WHERE site_id=$1 AND status='active' AND valid_until <= $2
			RETURNING `+visitColumns, siteID, now)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			v, err := scanVisit(rows)
			if err != nil {
				return err
			}
			out = append(out, v)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) RecordShadowCounters(ctx context.Context, siteID string, at time.Time, counters []ports.ShadowCounter) error {
	bucket := at.UTC().Truncate(time.Hour)
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		for _, c := range counters {
			if c.Count <= 0 {
				continue
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO role_shadow_counters
				(site_id, bucket_hour, outcome, rule_code, role_name,
				 identity_status, severity, count)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
				ON CONFLICT (site_id, bucket_hour, outcome, rule_code, role_name,
					identity_status, severity)
				DO UPDATE SET count = role_shadow_counters.count + EXCLUDED.count`,
				siteID, bucket, c.Outcome, c.RuleCode, c.RoleName,
				c.IdentityStatus, c.Severity, c.Count); err != nil {
				return err
			}
		}
		return nil
	})
}

func (d *DB) ShadowSummary(ctx context.Context, siteID string, from, to time.Time) (ports.ShadowSummary, error) {
	sum := ports.ShadowSummary{SiteID: siteID, From: from, To: to,
		WouldViolate: map[string]int64{}, UnknownBySev: map[string]int64{},
		ByRole: map[string]int64{}}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT outcome, rule_code, role_name,
			severity, SUM(count) FROM role_shadow_counters
			WHERE site_id=$1 AND bucket_hour >= $2 AND bucket_hour < $3
			GROUP BY outcome, rule_code, role_name, severity`, siteID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var outcome, ruleCode, roleName, severity string
			var count int64
			if err := rows.Scan(&outcome, &ruleCode, &roleName, &severity, &count); err != nil {
				return err
			}
			switch outcome {
			case "would_violate":
				sum.WouldViolate[ruleCode] += count
				sum.TotalWouldViol += count
				if roleName != "" {
					sum.ByRole[roleName] += count
				}
			case "suppressed":
				sum.Suppressed += count
			case "unknown_alert":
				sum.UnknownBySev[severity] += count
				sum.TotalUnknown += count
			}
		}
		return rows.Err()
	})
	return sum, err
}

func (d *DB) RoleRelayData(ctx context.Context, siteID string, now time.Time) (ports.RoleRelayData, error) {
	var out ports.RoleRelayData
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		exists, err := ensureSiteRolesTx(ctx, tx, siteID)
		if err != nil {
			return err
		}
		if !exists {
			return ports.ErrNotFound
		}
		rows, err := tx.QueryContext(ctx, `SELECT `+personRoleColumns+`
			FROM person_roles WHERE site_id=$1 ORDER BY sort_order, name, id`, siteID)
		if err != nil {
			return err
		}
		for rows.Next() {
			r, err := scanPersonRole(rows)
			if err != nil {
				rows.Close()
				return err
			}
			out.Roles = append(out.Roles, r)
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			return err
		}
		rows.Close()
		ruleRows, err := tx.QueryContext(ctx, `SELECT `+roleZoneRuleColumns+`
			FROM role_zone_rules WHERE site_id=$1
			ORDER BY role_id, zone_type NULLS LAST, zone_id NULLS LAST, id`, siteID)
		if err != nil {
			return err
		}
		for ruleRows.Next() {
			r, err := scanRoleZoneRule(ruleRows)
			if err != nil {
				ruleRows.Close()
				return err
			}
			out.Rules = append(out.Rules, r)
		}
		if err := ruleRows.Err(); err != nil {
			ruleRows.Close()
			return err
		}
		ruleRows.Close()
		out.Settings, err = scanRoleSettings(tx.QueryRowContext(ctx,
			`SELECT `+roleSettingsColumns+` FROM site_role_settings WHERE site_id=$1`, siteID))
		if err != nil {
			return err
		}
		// Only active, unexpired visits with an embedding can be
		// recognised at the edge; the rest exist for the record.
		visitRows, err := tx.QueryContext(ctx, `SELECT `+visitColumns+`
			FROM visits WHERE site_id=$1 AND status='active'
				AND valid_from <= $2 AND valid_until > $2
				AND embedding_enc IS NOT NULL
			ORDER BY valid_until, id`, siteID, now)
		if err != nil {
			return err
		}
		defer visitRows.Close()
		for visitRows.Next() {
			v, err := scanVisit(visitRows)
			if err != nil {
				return err
			}
			out.Visits = append(out.Visits, v)
		}
		return visitRows.Err()
	})
	if out.Roles == nil {
		out.Roles = []ports.PersonRole{}
	}
	if out.Rules == nil {
		out.Rules = []ports.RoleZoneRule{}
	}
	if out.Visits == nil {
		out.Visits = []ports.Visit{}
	}
	return out, err
}

// sortedRoleNames is a small deterministic-order helper for report code.
func sortedRoleNames(m map[string]int) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}
