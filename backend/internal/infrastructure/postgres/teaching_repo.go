package postgres

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.TeachingStore = (*DB)(nil)

const teachingClassColumns = `id, site_id, slug, display_name, kind, definition, counts_when,
	does_not_count, synonyms, safety, status, created_by, created_at, updated_at`

func scanTeachingClass(sc rowScanner) (ports.TeachingClass, error) {
	var c ports.TeachingClass
	var synonyms []byte
	err := sc.Scan(&c.ID, &c.SiteID, &c.Slug, &c.DisplayName, &c.Kind, &c.Definition,
		&c.CountsWhen, &c.DoesNotCount, &synonyms, &c.Safety, &c.Status, &c.CreatedBy,
		&c.CreatedAt, &c.UpdatedAt)
	if err != nil {
		return c, err
	}
	if len(synonyms) > 0 {
		_ = json.Unmarshal(synonyms, &c.Synonyms)
	}
	if c.Synonyms == nil {
		c.Synonyms = []string{}
	}
	return c, nil
}

func (d *DB) ListTeachingClasses(ctx context.Context, siteID string) ([]ports.TeachingClass, error) {
	out := []ports.TeachingClass{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT `+teachingClassColumns+`
			FROM teaching_classes WHERE site_id=$1 ORDER BY display_name, slug`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			c, err := scanTeachingClass(rows)
			if err != nil {
				return err
			}
			out = append(out, c)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) CreateTeachingClass(ctx context.Context, c ports.TeachingClass) (ports.TeachingClass, error) {
	var out ports.TeachingClass
	err := d.WithSiteTx(ctx, c.SiteID, func(tx *sql.Tx) error {
		syn, _ := json.Marshal(c.Synonyms)
		created, err := scanTeachingClass(tx.QueryRowContext(ctx, `INSERT INTO teaching_classes
			(site_id, slug, display_name, kind, definition, counts_when, does_not_count,
			 synonyms, safety, status, created_by)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) RETURNING `+teachingClassColumns,
			c.SiteID, c.Slug, c.DisplayName, c.Kind, c.Definition, c.CountsWhen,
			c.DoesNotCount, syn, c.Safety, c.Status, c.CreatedBy))
		if isUniqueViolation(err, "teaching_classes_site_id_slug_key") {
			return ports.ErrConflict
		}
		out = created
		return err
	})
	return out, err
}

func (d *DB) UpdateTeachingClass(ctx context.Context, siteID, classID string, c ports.TeachingClass) (ports.TeachingClass, error) {
	var out ports.TeachingClass
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		syn, _ := json.Marshal(c.Synonyms)
		updated, err := scanTeachingClass(tx.QueryRowContext(ctx, `UPDATE teaching_classes SET
			display_name=$3, kind=$4, definition=$5, counts_when=$6, does_not_count=$7,
			synonyms=$8, safety=$9, status=$10, updated_at=now()
			WHERE site_id=$1 AND id=$2 RETURNING `+teachingClassColumns,
			siteID, classID, c.DisplayName, c.Kind, c.Definition, c.CountsWhen,
			c.DoesNotCount, syn, c.Safety, c.Status))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		out = updated
		return err
	})
	return out, err
}

func (d *DB) DeleteTeachingClass(ctx context.Context, siteID, classID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx,
			`DELETE FROM teaching_classes WHERE site_id=$1 AND id=$2`, siteID, classID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}

const teachingExampleColumns = `id, site_id, class_id, source, media_path, sha256, boxes,
	split, status, note, created_by, created_at`

func scanTeachingExample(sc rowScanner) (ports.TeachingExample, error) {
	var e ports.TeachingExample
	var boxes []byte
	err := sc.Scan(&e.ID, &e.SiteID, &e.ClassID, &e.Source, &e.MediaPath, &e.SHA256,
		&boxes, &e.Split, &e.Status, &e.Note, &e.CreatedBy, &e.CreatedAt)
	if err != nil {
		return e, err
	}
	if len(boxes) > 0 {
		_ = json.Unmarshal(boxes, &e.Boxes)
	}
	if e.Boxes == nil {
		e.Boxes = []ports.TeachingBox{}
	}
	return e, nil
}

func (d *DB) ListTeachingExamples(ctx context.Context, siteID, classID string, limit int) ([]ports.TeachingExample, error) {
	out := []ports.TeachingExample{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT `+teachingExampleColumns+`
			FROM teaching_examples WHERE site_id=$1 AND class_id=$2
			ORDER BY created_at DESC LIMIT $3`, siteID, classID, limit)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			e, err := scanTeachingExample(rows)
			if err != nil {
				return err
			}
			out = append(out, e)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) AddTeachingExample(ctx context.Context, e ports.TeachingExample) (ports.TeachingExample, error) {
	var out ports.TeachingExample
	err := d.WithSiteTx(ctx, e.SiteID, func(tx *sql.Tx) error {
		var one int
		err := tx.QueryRowContext(ctx,
			`SELECT 1 FROM teaching_classes WHERE site_id=$1 AND id=$2`, e.SiteID, e.ClassID).Scan(&one)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		boxes, _ := json.Marshal(e.Boxes)
		created, err := scanTeachingExample(tx.QueryRowContext(ctx, `INSERT INTO teaching_examples
			(site_id, class_id, source, media_path, sha256, boxes, split, status, note, created_by)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) RETURNING `+teachingExampleColumns,
			e.SiteID, e.ClassID, e.Source, e.MediaPath, e.SHA256, boxes, e.Split,
			e.Status, e.Note, e.CreatedBy))
		if isUniqueViolation(err, "idx_teaching_examples_dedupe") {
			return ports.ErrConflict
		}
		out = created
		return err
	})
	return out, err
}

func (d *DB) UpdateTeachingExample(ctx context.Context, siteID, exampleID, split, status string) (ports.TeachingExample, error) {
	var out ports.TeachingExample
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		updated, err := scanTeachingExample(tx.QueryRowContext(ctx, `UPDATE teaching_examples
			SET split=$3, status=$4 WHERE site_id=$1 AND id=$2
			RETURNING `+teachingExampleColumns, siteID, exampleID, split, status))
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		out = updated
		return err
	})
	return out, err
}

func (d *DB) DeleteTeachingExample(ctx context.Context, siteID, exampleID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx,
			`DELETE FROM teaching_examples WHERE site_id=$1 AND id=$2`, siteID, exampleID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}

const assignmentColumns = `id, site_id, class_id, target_kind, target_id, action,
	severity, enabled, created_by, created_at`

func scanAssignment(sc rowScanner) (ports.ClassAssignment, error) {
	var a ports.ClassAssignment
	err := sc.Scan(&a.ID, &a.SiteID, &a.ClassID, &a.TargetKind, &a.TargetID,
		&a.Action, &a.Severity, &a.Enabled, &a.CreatedBy, &a.CreatedAt)
	return a, err
}

func (d *DB) ListClassAssignments(ctx context.Context, siteID string) ([]ports.ClassAssignment, error) {
	out := []ports.ClassAssignment{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT `+assignmentColumns+`
			FROM teaching_class_assignments WHERE site_id=$1 ORDER BY created_at`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			a, err := scanAssignment(rows)
			if err != nil {
				return err
			}
			out = append(out, a)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) PutClassAssignment(ctx context.Context, a ports.ClassAssignment) (ports.ClassAssignment, error) {
	var out ports.ClassAssignment
	err := d.WithSiteTx(ctx, a.SiteID, func(tx *sql.Tx) error {
		var one int
		err := tx.QueryRowContext(ctx,
			`SELECT 1 FROM teaching_classes WHERE site_id=$1 AND id=$2`, a.SiteID, a.ClassID).Scan(&one)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		created, err := scanAssignment(tx.QueryRowContext(ctx, `INSERT INTO teaching_class_assignments
			(site_id, class_id, target_kind, target_id, action, severity, enabled, created_by)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
			ON CONFLICT (site_id, class_id, target_kind, target_id, action)
			DO UPDATE SET severity=EXCLUDED.severity, enabled=EXCLUDED.enabled
			RETURNING `+assignmentColumns,
			a.SiteID, a.ClassID, a.TargetKind, a.TargetID, a.Action, a.Severity,
			a.Enabled, a.CreatedBy))
		out = created
		return err
	})
	return out, err
}

func (d *DB) DeleteClassAssignment(ctx context.Context, siteID, assignmentID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx,
			`DELETE FROM teaching_class_assignments WHERE site_id=$1 AND id=$2`, siteID, assignmentID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}

func (d *DB) TeachingReadiness(ctx context.Context, siteID string) ([]ports.ClassReadiness, error) {
	out := []ports.ClassReadiness{}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(ctx, `SELECT c.id, c.slug, c.display_name,
			COUNT(e.id) FILTER (WHERE e.status='approved' AND e.split='train'),
			COUNT(e.id) FILTER (WHERE e.status='approved' AND e.split='gold'),
			COUNT(e.id) FILTER (WHERE e.status='pending'),
			COUNT(e.id) FILTER (WHERE e.status='rejected'),
			(SELECT COUNT(*) FROM teaching_class_assignments a
			 WHERE a.site_id=c.site_id AND a.class_id=c.id AND a.enabled)
			FROM teaching_classes c
			LEFT JOIN teaching_examples e ON e.class_id=c.id AND e.site_id=c.site_id
			WHERE c.site_id=$1
			GROUP BY c.id, c.slug, c.display_name ORDER BY c.display_name`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var r ports.ClassReadiness
			if err := rows.Scan(&r.ClassID, &r.Slug, &r.DisplayName, &r.ApprovedTrain,
				&r.ApprovedGold, &r.Pending, &r.Rejected, &r.Assignments); err != nil {
				return err
			}
			out = append(out, r)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) CreateAssistantAction(ctx context.Context, a ports.AssistantAction) (ports.AssistantAction, error) {
	var out ports.AssistantAction
	err := d.WithSiteTx(ctx, a.SiteID, func(tx *sql.Tx) error {
		params, _ := json.Marshal(a.Params)
		err := tx.QueryRowContext(ctx, `INSERT INTO assistant_actions
			(site_id, actor_id, intent, summary, params, expires_at)
			VALUES ($1,$2,$3,$4,$5,$6)
			RETURNING id, status, created_at`,
			a.SiteID, a.ActorID, a.Intent, a.Summary, params, a.ExpiresAt).
			Scan(&a.ID, &a.Status, &a.CreatedAt)
		out = a
		return err
	})
	return out, err
}

func (d *DB) ClaimAssistantAction(ctx context.Context, siteID, actionID, actorID string, now time.Time) (ports.AssistantAction, error) {
	var out ports.AssistantAction
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var params []byte
		err := tx.QueryRowContext(ctx, `UPDATE assistant_actions SET status='executed'
			WHERE site_id=$1 AND id=$2 AND actor_id=$3 AND status='proposed' AND expires_at>$4
			RETURNING id, site_id, actor_id, intent, summary, params, status, expires_at, created_at`,
			siteID, actionID, actorID, now).Scan(&out.ID, &out.SiteID, &out.ActorID,
			&out.Intent, &out.Summary, &params, &out.Status, &out.ExpiresAt, &out.CreatedAt)
		if err == sql.ErrNoRows {
			return ports.ErrNotFound
		}
		if err != nil {
			return err
		}
		if len(params) > 0 {
			if err := json.Unmarshal(params, &out.Params); err != nil {
				return err
			}
		}
		return nil
	})
	if errors.Is(err, ports.ErrNotFound) {
		return ports.AssistantAction{}, err
	}
	return out, err
}

func (d *DB) RejectAssistantAction(ctx context.Context, siteID, actionID, actorID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE assistant_actions SET status='rejected'
			WHERE site_id=$1 AND id=$2 AND actor_id=$3 AND status='proposed'`,
			siteID, actionID, actorID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrNotFound
		}
		return nil
	})
}
