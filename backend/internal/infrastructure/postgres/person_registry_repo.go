package postgres

import (
	"context"
	"database/sql"
	"errors"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/lib/pq"
)

var _ ports.PersonRegistryStore = (*DB)(nil)

const personColumns = `persons.id, persons.site_id, persons.business_id, persons.full_name,
	COALESCE(persons.photo_evidence_id::text, ''),
	persons.face_embedding_enc IS NOT NULL, persons.enrolled_by,
	(SELECT COUNT(*) FROM violations v WHERE v.site_id = persons.site_id AND v.person_id = persons.business_id),
	persons.role_id::text,
	COALESCE((SELECT r.name FROM person_roles r WHERE r.id = persons.role_id), ''),
	COALESCE((SELECT r.is_system FROM person_roles r WHERE r.id = persons.role_id), false),
	persons.created_at, persons.updated_at`

func scanPerson(sc rowScanner) (ports.Person, error) {
	var p ports.Person
	err := sc.Scan(&p.ID, &p.SiteID, &p.BusinessID, &p.FullName, &p.PhotoID,
		&p.HasEmbedding, &p.EnrolledBy, &p.ViolationCount,
		&p.RoleID, &p.RoleName, &p.RoleIsSystem, &p.CreatedAt, &p.UpdatedAt)
	return p, err
}

// isUniqueViolation reports whether err is a Postgres unique violation on
// the named constraint.
func isUniqueViolation(err error, constraint string) bool {
	var pqErr *pq.Error
	return errors.As(err, &pqErr) && pqErr.Code == "23505" && pqErr.Constraint == constraint
}

// CreateRegistryPerson enrolls one person inside the site's tenant scope. The
// site must exist (mirroring InsertReviewItem): an unknown site returns
// ports.ErrNotFound instead of a foreign-key failure, and a business id
// already enrolled in the site returns ports.ErrPersonExists.
func (d *DB) CreateRegistryPerson(ctx context.Context, siteID string, p ports.Person, embeddingEnc string) (ports.Person, error) {
	var out ports.Person
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		if _, err := ensureSiteRolesTx(ctx, tx, siteID); err != nil {
			return err
		}
		var err error
		out, err = insertPersonTx(ctx, tx, siteID, p, embeddingEnc)
		return err
	})
	return out, err
}

func (d *DB) ListRegistryPersons(ctx context.Context, siteID string) ([]ports.Person, error) {
	out := []ports.Person{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT `+personColumns+` FROM persons
			WHERE site_id=$1 ORDER BY full_name, business_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			p, err := scanPerson(rows)
			if err != nil {
				return err
			}
			out = append(out, p)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) FindRegistryPerson(ctx context.Context, siteID, personID string) (ports.Person, error) {
	var out ports.Person
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		p, err := scanPerson(tx.QueryRowContext(ctx, `SELECT `+personColumns+`
			FROM persons WHERE site_id=$1 AND id=$2`, siteID, personID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out = p
		return nil
	})
	return out, err
}

func (d *DB) FindRegistryPersonByBusinessID(ctx context.Context, siteID, businessID string) (ports.Person, error) {
	var out ports.Person
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		p, err := scanPerson(tx.QueryRowContext(ctx, `SELECT `+personColumns+`
			FROM persons WHERE site_id=$1 AND business_id=$2`, siteID, businessID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out = p
		return nil
	})
	return out, err
}

func (d *DB) UpdateRegistryPerson(ctx context.Context, siteID, personID string, fullName *string, embeddingEnc *string) (ports.Person, error) {
	var out ports.Person
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		sets := []string{"updated_at = now()"}
		args := []interface{}{siteID, personID}
		if fullName != nil {
			args = append(args, *fullName)
			sets = append(sets, "full_name = $"+strconv.Itoa(len(args)))
		}
		if embeddingEnc != nil {
			args = append(args, *embeddingEnc)
			sets = append(sets, "face_embedding_enc = $"+strconv.Itoa(len(args)))
		}
		var updatedID string
		err := tx.QueryRowContext(ctx, `UPDATE persons SET `+
			strings.Join(sets, ", ")+` WHERE site_id=$1 AND id=$2 RETURNING id::text`, args...).Scan(&updatedID)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out, err = scanPerson(tx.QueryRowContext(ctx, `SELECT `+personColumns+`
			FROM persons WHERE site_id=$1 AND id=$2`, siteID, updatedID))
		return err
	})
	return out, err
}

// SavePersonPhoto stores one sealed photo and points the person at it.
// The identical photo (same sha256) already stored for the person is a
// no-op returning the existing id, mirroring employee_photos.
func (d *DB) SavePersonPhoto(ctx context.Context, siteID, personID string, sealed []byte, mimeType, sha256Hex string, byteSize int, createdBy string) (string, error) {
	var photoID string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM persons WHERE site_id=$1 AND id=$2`, siteID, personID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		err := tx.QueryRowContext(ctx, `SELECT id::text FROM person_photos
			WHERE site_id=$1 AND person_id=$2 AND sha256=$3`, siteID, personID, sha256Hex).Scan(&photoID)
		if err != nil && err != sql.ErrNoRows {
			return err
		}
		if err == sql.ErrNoRows {
			if err := tx.QueryRowContext(ctx, `INSERT INTO person_photos
				(site_id, person_id, sealed, mime_type, sha256, byte_size, created_by)
				VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id::text`,
				siteID, personID, sealed, mimeType, sha256Hex, byteSize, createdBy).Scan(&photoID); err != nil {
				return err
			}
		}
		_, err = tx.ExecContext(ctx, `UPDATE persons SET photo_evidence_id=$3, updated_at=now()
			WHERE site_id=$1 AND id=$2`, siteID, personID, photoID)
		return err
	})
	return photoID, err
}

func (d *DB) OpenPersonPhoto(ctx context.Context, siteID, personID, photoID string) ([]byte, string, error) {
	var sealed []byte
	var mime string
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		err := tx.QueryRowContext(ctx, `SELECT ph.sealed, ph.mime_type FROM person_photos ph
			JOIN persons p ON p.id = ph.person_id AND p.site_id = ph.site_id
			WHERE ph.site_id=$1 AND ph.person_id=$2 AND ph.id=$3 AND p.photo_evidence_id = ph.id`,
			siteID, personID, photoID).Scan(&sealed, &mime)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		return err
	})
	return sealed, mime, err
}

func (d *DB) FindViolationAttribution(ctx context.Context, siteID, violationID string) (ports.ViolationAttribution, error) {
	var out ports.ViolationAttribution
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var personID, source sql.NullString
		var conf sql.NullFloat64
		err := tx.QueryRowContext(ctx, `SELECT id::text, site_id::text, person_id, person_match_source,
			person_match_confidence, snapshot_path FROM violations WHERE site_id=$1 AND id=$2`,
			siteID, violationID).Scan(&out.ID, &out.SiteID, &personID, &source, &conf, &out.SnapshotPath)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out.PersonID = personID.String
		out.MatchSource = source.String
		if conf.Valid {
			v := conf.Float64
			out.MatchConfidence = &v
		}
		return nil
	})
	return out, err
}

func (d *DB) SetViolationAttribution(ctx context.Context, siteID, violationID, businessID, source string, confidence *float64) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var conf interface{}
		if confidence != nil {
			conf = *confidence
		}
		res, err := tx.ExecContext(ctx, `UPDATE violations SET person_id=$3, person_match_source=$4,
			person_match_confidence=$5, updated_at=now() WHERE site_id=$1 AND id=$2`,
			siteID, violationID, businessID, source, conf)
		if err != nil {
			return err
		}
		n, err := res.RowsAffected()
		if err != nil {
			return err
		}
		if n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}

func (d *DB) ClearViolationAttribution(ctx context.Context, siteID, violationID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE violations SET person_id=NULL, person_match_source=NULL,
			person_match_confidence=NULL, updated_at=now() WHERE site_id=$1 AND id=$2`,
			siteID, violationID)
		if err != nil {
			return err
		}
		n, err := res.RowsAffected()
		if err != nil {
			return err
		}
		if n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}

// RecordDwellEpisode stores one completed episode inside the site's
// tenant scope. Duration is recomputed from the two timestamps here, so
// the stored figure is the backend's own arithmetic whatever the worker
// sent. A person id that is not enrolled in the site returns
// ports.ErrNotFound: an episode is never attributed to an invented
// identity.
func (d *DB) RecordDwellEpisode(ctx context.Context, siteID string, ep ports.DwellEpisode) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM sites WHERE id=$1`, siteID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		var person interface{}
		if ep.PersonID != "" {
			var enrolled int
			if err := tx.QueryRowContext(ctx, `SELECT 1 FROM persons WHERE site_id=$1 AND business_id=$2`,
				siteID, ep.PersonID).Scan(&enrolled); err == sql.ErrNoRows {
				return ports.ErrNotFound
			} else if err != nil {
				return err
			}
			person = ep.PersonID
		}
		var cluster interface{}
		if ep.ClusterRef != "" {
			cluster = ep.ClusterRef
		}
		duration := int(ep.ExitedAt.Sub(ep.EnteredAt).Seconds())
		var limitSec interface{}
		if ep.LimitSec != nil {
			limitSec = *ep.LimitSec
		}
		var roleID interface{}
		if ep.RoleID != "" {
			roleID = ep.RoleID
		}
		_, err := tx.ExecContext(ctx, `INSERT INTO dwell_episodes
			(id, site_id, door_id, person_id, cluster_ref, entered_at, exited_at, duration_sec, over_threshold,
			 limit_sec, over_limit, role_id, role_name_snapshot, rule_code, rules_version)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15) ON CONFLICT (id) DO NOTHING`,
			ep.ID, siteID, ep.DoorID, person, cluster, ep.EnteredAt, ep.ExitedAt, duration, ep.OverThreshold,
			limitSec, ep.OverLimit, roleID, ep.RoleName, ep.RuleCode, ep.RulesVersion)
		return err
	})
}

func (d *DB) AttributeDwellCluster(ctx context.Context, siteID, clusterRef, businessID string) (int, error) {
	moved := 0
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE dwell_episodes SET person_id=$3
			WHERE site_id=$1 AND cluster_ref=$2 AND person_id IS NULL`, siteID, clusterRef, businessID)
		if err != nil {
			return err
		}
		n, err := res.RowsAffected()
		if err != nil {
			return err
		}
		moved = int(n)
		return nil
	})
	return moved, err
}

// MonthlyPersonReport aggregates one site's month. Violations join the
// registry on (site_id, business_id = person_id) — the same key the rest
// of the platform uses for a violation's person — so registry persons
// with activity appear with their enrolled name, and every violation
// without a registry match falls into the unknown remainder rather than
// disappearing.
func (d *DB) MonthlyPersonReport(ctx context.Context, siteID string, from, to time.Time) (ports.MonthlyPersonReport, error) {
	rep := ports.MonthlyPersonReport{SiteID: siteID, From: from, To: to,
		Persons: []ports.PersonMonthRow{}, UnknownByType: map[string]int{}, UnknownDwell: []ports.UnknownDwellCluster{},
		ByRole: map[string]int{}, ByRule: map[string]int{},
		UnknownAlerts: ports.UnknownAlertMonth{BySeverity: map[string]int{}, ByCause: map[string]int{}, ByResolution: map[string]int{}}}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT v.person_id, COALESCE(p.full_name, ''), v.type, COUNT(*),
			MIN(v.created_at), MAX(v.created_at), COALESCE(p.id::text, ''), COALESCE(p.photo_evidence_id::text, ''),
			COALESCE((SELECT r.name FROM person_roles r WHERE r.id = p.role_id), ''),
			COALESCE(v.role_name_snapshot, ''), COALESCE(v.rule_code, '')
			FROM violations v LEFT JOIN persons p ON p.site_id = v.site_id AND p.business_id = v.person_id
			WHERE v.site_id=$1 AND v.created_at >= $2 AND v.created_at < $3
			GROUP BY v.person_id, p.full_name, v.type, p.id, p.photo_evidence_id, p.role_id,
				v.role_name_snapshot, v.rule_code`, siteID, from, to)
		if err != nil {
			return err
		}
		defer rows.Close()
		byPerson := map[string]*ports.PersonMonthRow{}
		for rows.Next() {
			var personID sql.NullString
			var fullName, vtype, registryID, photoID, roleName, roleSnapshot, ruleCode string
			var count int
			var first, last time.Time
			if err := rows.Scan(&personID, &fullName, &vtype, &count, &first, &last, &registryID, &photoID,
				&roleName, &roleSnapshot, &ruleCode); err != nil {
				return err
			}
			// Role/rule breakdowns count every violation that carries a
			// snapshot, whoever it is attributed to; legacy violations
			// without one stay absent rather than guessed.
			if roleSnapshot != "" {
				rep.ByRole[roleSnapshot] += count
			}
			if ruleCode != "" {
				rep.ByRule[ruleCode] += count
			}
			if !personID.Valid || personID.String == "" || personID.String == "unidentified" || fullName == "" {
				// No registry match: the unknown remainder. (A person_id
				// naming someone outside the registry stays unknown too —
				// the report never presents an unenrolled id as a person.)
				rep.UnknownTotal += count
				rep.UnknownByType[vtype] += count
				continue
			}
			row, ok := byPerson[personID.String]
			if !ok {
				row = &ports.PersonMonthRow{PersonID: registryID, PhotoID: photoID, BusinessID: personID.String,
					FullName: fullName, RoleName: roleName, ByType: map[string]int{}, ByRule: map[string]int{}}
				byPerson[personID.String] = row
			}
			row.Total += count
			row.ByType[vtype] += count
			if ruleCode != "" {
				row.ByRule[ruleCode] += count
			}
			if row.FirstAt == nil || first.Before(*row.FirstAt) {
				f := first
				row.FirstAt = &f
			}
			if row.LastAt == nil || last.After(*row.LastAt) {
				l := last
				row.LastAt = &l
			}
		}
		if err := rows.Err(); err != nil {
			return err
		}
		rows.Close()

		dwell, err := tx.QueryContext(ctx, `SELECT person_id, cluster_ref, COUNT(*),
			COALESCE(SUM(duration_sec),0), COALESCE(SUM(CASE WHEN over_threshold THEN 1 ELSE 0 END),0),
			COALESCE(SUM(CASE WHEN over_limit THEN 1 ELSE 0 END),0),
			COALESCE(MAX(duration_sec),0)
			FROM dwell_episodes WHERE site_id=$1 AND entered_at >= $2 AND entered_at < $3
			GROUP BY person_id, cluster_ref`, siteID, from, to)
		if err != nil {
			return err
		}
		type dwellAgg struct {
			personID, clusterRef string
			visits, over         int
			overLimit            int
			totalSec, longestSec int64
		}
		var aggs []dwellAgg
		for dwell.Next() {
			var personID, clusterRef sql.NullString
			var a dwellAgg
			if err := dwell.Scan(&personID, &clusterRef, &a.visits, &a.totalSec, &a.over, &a.overLimit, &a.longestSec); err != nil {
				return err
			}
			a.personID = personID.String
			a.clusterRef = clusterRef.String
			aggs = append(aggs, a)
		}
		if err := dwell.Err(); err != nil {
			return err
		}
		dwell.Close()
		for _, a := range aggs {
			if a.personID == "" {
				rep.UnknownDwell = append(rep.UnknownDwell, ports.UnknownDwellCluster{
					ClusterRef: a.clusterRef, Visits: a.visits, TotalSec: a.totalSec,
					OverThreshold: a.over, LongestSec: a.longestSec})
				continue
			}
			row, ok := byPerson[a.personID]
			if !ok {
				// Dwell-only person: enrolled (episodes are validated
				// against the registry at ingestion), named from it.
				var name, registryID, photoID string
				if err := tx.QueryRowContext(ctx, `SELECT full_name, id::text, COALESCE(photo_evidence_id::text, '') FROM persons
					WHERE site_id=$1 AND business_id=$2`, siteID, a.personID).Scan(&name, &registryID, &photoID); err != nil {
					return err
				}
				row = &ports.PersonMonthRow{PersonID: registryID, PhotoID: photoID, BusinessID: a.personID, FullName: name, ByType: map[string]int{}, ByRule: map[string]int{}}
				byPerson[a.personID] = row
			}
			row.DwellVisits += a.visits
			row.DwellTotalSec += a.totalSec
			row.DwellOverThreshold += a.over
			row.DwellOverLimit += a.overLimit
			if a.longestSec > row.DwellLongestSec {
				row.DwellLongestSec = a.longestSec
			}
		}
		// Unknown alerts are their own section: counts by severity, cause
		// and resolution outcome over the same window, never merged into
		// violation totals.
		alertRows, err := tx.QueryContext(ctx, `SELECT severity, identity_status, status, COUNT(*)
			FROM unknown_alerts WHERE site_id=$1 AND first_seen_at >= $2 AND first_seen_at < $3
			GROUP BY severity, identity_status, status`, siteID, from, to)
		if err != nil {
			return err
		}
		for alertRows.Next() {
			var severity, cause, status string
			var count int
			if err := alertRows.Scan(&severity, &cause, &status, &count); err != nil {
				alertRows.Close()
				return err
			}
			rep.UnknownAlerts.Total += count
			rep.UnknownAlerts.BySeverity[severity] += count
			rep.UnknownAlerts.ByCause[cause] += count
			rep.UnknownAlerts.ByResolution[status] += count
		}
		if err := alertRows.Err(); err != nil {
			alertRows.Close()
			return err
		}
		alertRows.Close()
		for _, row := range byPerson {
			rep.Persons = append(rep.Persons, *row)
		}
		return nil
	})
	if err != nil {
		return rep, err
	}
	sort.Slice(rep.Persons, func(i, j int) bool {
		if rep.Persons[i].Total != rep.Persons[j].Total {
			return rep.Persons[i].Total > rep.Persons[j].Total
		}
		if rep.Persons[i].FullName != rep.Persons[j].FullName {
			return rep.Persons[i].FullName < rep.Persons[j].FullName
		}
		return rep.Persons[i].BusinessID < rep.Persons[j].BusinessID
	})
	sort.Slice(rep.UnknownDwell, func(i, j int) bool {
		if rep.UnknownDwell[i].Visits != rep.UnknownDwell[j].Visits {
			return rep.UnknownDwell[i].Visits > rep.UnknownDwell[j].Visits
		}
		return rep.UnknownDwell[i].ClusterRef < rep.UnknownDwell[j].ClusterRef
	})
	return rep, nil
}

// personDwellEpisodeCap bounds one person's dwell history read: the
// detail screen shows recent stays, and the monthly report carries the
// full month's totals, so the episode list itself stays small.
const personDwellEpisodeCap = 200

func (d *DB) ListRegistryEmbeddings(ctx context.Context, siteID string) ([]ports.RegistryEmbedding, error) {
	out := []ports.RegistryEmbedding{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT id::text, business_id, full_name, role_id::text, face_embedding_enc
			FROM persons WHERE site_id=$1 AND face_embedding_enc IS NOT NULL
			ORDER BY business_id, id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var e ports.RegistryEmbedding
			if err := rows.Scan(&e.PersonID, &e.BusinessID, &e.FullName, &e.RoleID, &e.EmbeddingEnc); err != nil {
				return err
			}
			out = append(out, e)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) DeleteRegistryPerson(ctx context.Context, siteID, personID string) (ports.Person, error) {
	var out ports.Person
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		p, err := scanPerson(tx.QueryRowContext(ctx, `SELECT `+personColumns+`
			FROM persons WHERE site_id=$1 AND id=$2`, siteID, personID))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		out = p
		// The registry row goes first in spirit: its photos cascade with
		// it (fk_persons_photo / person_photos.person_id), and what named
		// the person elsewhere is unwound in the same transaction — the
		// violations return to unknown, the dwell record goes with them.
		if _, err := tx.ExecContext(ctx, `DELETE FROM dwell_episodes
			WHERE site_id=$1 AND person_id=$2`, siteID, p.BusinessID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE violations
			SET person_id=NULL, person_match_confidence=NULL, person_match_source=NULL
			WHERE site_id=$1 AND person_id=$2`, siteID, p.BusinessID); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `DELETE FROM persons WHERE site_id=$1 AND id=$2`, siteID, personID)
		return err
	})
	return out, err
}

func (d *DB) PersonDwell(ctx context.Context, siteID, businessID string) (ports.PersonDwellSummary, []ports.PersonDwellEpisode, error) {
	var summary ports.PersonDwellSummary
	episodes := []ports.PersonDwellEpisode{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var one int
		if err := tx.QueryRowContext(ctx, `SELECT 1 FROM persons WHERE site_id=$1 AND business_id=$2`,
			siteID, businessID).Scan(&one); err == sql.ErrNoRows {
			return ports.ErrNotFound
		} else if err != nil {
			return err
		}
		if err := tx.QueryRowContext(ctx, `SELECT COUNT(*), COALESCE(SUM(duration_sec),0),
			COALESCE(SUM(CASE WHEN over_threshold THEN 1 ELSE 0 END),0),
			COALESCE(SUM(CASE WHEN over_limit THEN 1 ELSE 0 END),0), COALESCE(MAX(duration_sec),0)
			FROM dwell_episodes WHERE site_id=$1 AND person_id=$2`, siteID, businessID).Scan(
			&summary.Visits, &summary.TotalSec, &summary.OverThreshold, &summary.OverLimit, &summary.LongestSec); err != nil {
			return err
		}
		rows, err := tx.QueryContext(ctx, `SELECT e.id::text, e.door_id, COALESCE(fd.name, ''), e.entered_at, e.exited_at,
			e.duration_sec, e.over_threshold, e.limit_sec, e.over_limit,
			COALESCE(e.role_name_snapshot, ''), COALESCE(e.rule_code, '')
			FROM dwell_episodes e
			LEFT JOIN floor_doors fd ON fd.site_id = e.site_id AND fd.door_id = e.door_id
			WHERE e.site_id=$1 AND e.person_id=$2
			ORDER BY e.entered_at DESC LIMIT $3`, siteID, businessID, personDwellEpisodeCap)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var ep ports.PersonDwellEpisode
			var limitSec sql.NullFloat64
			if err := rows.Scan(&ep.ID, &ep.DoorID, &ep.DoorName, &ep.EnteredAt, &ep.ExitedAt,
				&ep.DurationSec, &ep.OverThreshold, &limitSec, &ep.OverLimit,
				&ep.RoleName, &ep.RuleCode); err != nil {
				return err
			}
			if limitSec.Valid {
				v := limitSec.Float64
				ep.LimitSec = &v
			}
			episodes = append(episodes, ep)
		}
		return rows.Err()
	})
	return summary, episodes, err
}
