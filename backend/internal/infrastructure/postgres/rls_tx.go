package postgres

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	_ "github.com/lib/pq"
)

type DB struct {
	pool *sql.DB
}

func (d *DB) Close() error {
	return d.pool.Close()
}

func (d *DB) Pool() *sql.DB {
	return d.pool
}

func NewDBFromPool(pool *sql.DB) *DB {
	return &DB{pool: pool}
}

func NewPostgresRepo(pool *sql.DB) *DB {
	return &DB{pool: pool}
}

// WithSiteTx executes a transaction bounded to a specific tenant site_id.
// It sets the session setting 'app.site_id' locally via parameterized set_config,
// which PostgreSQL Row-Level Security policies enforce.
func (d *DB) WithSiteTx(ctx context.Context, siteID string, fn func(tx *sql.Tx) error) error {
	tx, err := d.pool.BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelReadCommitted})
	if err != nil {
		return fmt.Errorf("begin tx: %w", err)
	}
	defer tx.Rollback()

	// Enforce tenant boundary in RLS with parameterized query to prevent SQL injection
	if _, err := tx.ExecContext(ctx, "SELECT set_config('app.site_id', $1, true)", siteID); err != nil {
		return fmt.Errorf("set site_id RLS context: %w", err)
	}

	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}

// InsertEvent inserts an event into the partitioned table and enqueues an outbox row atomically.
func (d *DB) InsertEvent(ctx context.Context, event *domain.Event) error {
	return d.WithSiteTx(ctx, event.SiteID, func(tx *sql.Tx) error {
		// 0. The camera must be registered for this site. A valid worker token alone must not be
		// able to create events for cameras that do not exist or that belong to another site.
		var known bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM cameras WHERE site_id = $1 AND camera_id = $2)`, event.SiteID, event.CameraID).Scan(&known); err != nil {
			return fmt.Errorf("check camera: %w", err)
		}
		if !known {
			return domain.ErrInvalidCameraID
		}

		// 0b. A worker may claim a face match. It is accepted only for an active employee of this site
		// while the admin's face-matching switch is on, and it is stored as a lead for a person to
		// confirm (never as a confirmed identification). Anything else is stored anonymously.
		if event.EmployeeID != "" {
			var name string
			err := tx.QueryRowContext(ctx, `SELECT e.full_name FROM employees e
				JOIN site_identity_settings s ON s.site_id = e.site_id AND s.face_matching
				WHERE e.site_id = $1 AND e.employee_id = $2 AND e.is_active`, event.SiteID, event.EmployeeID).Scan(&name)
			if err == nil {
				event.EmployeeName = name
				event.SubjectStatus = "IDENTIFIED_LEAD"
			} else if err == sql.ErrNoRows {
				event.EmployeeID, event.EmployeeName = "", ""
			} else {
				return fmt.Errorf("check employee: %w", err)
			}
		}

		// 1. Insert into partitioned events table
		eventQuery := `
			INSERT INTO events (
				event_id, site_id, camera_id, zone_id, event_type, severity,
				occurred_at, received_at, model_id, model_version, rule_id, rule_version,
				confidence, snapshot_rel_path, subject_status, employee_id, employee_name, state
			) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18)
			ON CONFLICT (event_id, site_id, occurred_at) DO NOTHING`

		res, err := tx.ExecContext(ctx, eventQuery,
			event.EventID, event.SiteID, event.CameraID, event.ZoneID, event.EventType, string(event.Severity),
			event.OccurredAt, event.ReceivedAt, event.ModelID, event.ModelVersion, event.RuleID, event.RuleVersion,
			event.Confidence, event.SnapshotRelPath, event.SubjectStatus, event.EmployeeID, event.EmployeeName, string(event.State),
		)
		if err != nil {
			return fmt.Errorf("insert event: %w", err)
		}
		if rows, _ := res.RowsAffected(); rows == 0 {
			return domain.ErrDuplicateEvent
		}

		// 1b. Update real-time presence if subject is identified
		if event.SubjectStatus == "IDENTIFIED" && event.EmployeeID != "" {
			presenceQuery := `
				INSERT INTO employee_presence (site_id, employee_id, camera_id, zone_id, confidence, last_seen_at)
				VALUES ($1, $2, $3, $4, $5, $6)
				ON CONFLICT (site_id, employee_id) DO UPDATE SET
					camera_id = EXCLUDED.camera_id,
					zone_id = EXCLUDED.zone_id,
					confidence = EXCLUDED.confidence,
					last_seen_at = EXCLUDED.last_seen_at`
			_, _ = tx.ExecContext(ctx, presenceQuery, event.SiteID, event.EmployeeID, event.CameraID, event.ZoneID, event.Confidence, event.OccurredAt)
		}

		// 1c. Insert corresponding violation record into violations table (Part 4 requirement)
		var vID uuid.UUID
		if parsed, err := uuid.Parse(event.EventID); err == nil {
			vID = parsed
		} else {
			vID = uuid.New()
		}

		// Attribution known at emission (role-rule violations) names the
		// enrolled person directly; the employee face-match lead remains
		// the legacy fallback.
		attributedID := event.EmployeeID
		if event.PersonBusinessID != "" {
			attributedID = event.PersonBusinessID
		}
		personIDVal := sql.NullString{String: attributedID, Valid: attributedID != ""}
		var matchConfidence interface{}
		var matchSource interface{}
		if event.PersonBusinessID != "" {
			matchConfidence = event.PersonMatchConfidence
			matchSource = "auto"
		}
		violationQuery := `
			INSERT INTO violations (
				id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at, event_id, event_occurred_at,
				zone_id, zone_name, rule_text,
				person_match_confidence, person_match_source,
				role_id, role_name_snapshot, rule_code, identity_status, visit_id, rules_version
			) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NULLIF($13,''), NULLIF($14,''), NULLIF($15,''),
				$16, $17, NULLIF($18,'')::uuid, NULLIF($19,''), NULLIF($20,''), NULLIF($21,''), NULLIF($22,'')::uuid, NULLIF($23,''))
			ON CONFLICT (id) DO NOTHING`
		if _, err := tx.ExecContext(ctx, violationQuery,
			vID, personIDVal, event.CameraID, event.SiteID, event.EventType, event.SnapshotRelPath,
			string(event.State), "Ingested via edge AI worker", event.OccurredAt, event.OccurredAt, event.EventID, event.OccurredAt,
			event.ZoneID, event.ZoneName, event.RuleText,
			matchConfidence, matchSource,
			event.RoleID, event.RoleName, event.RuleCode, event.IdentityStatus, event.VisitID, event.RulesVersion,
		); err != nil {
			return fmt.Errorf("failed to insert violation record: %w", err)
		}

		// 2. Enqueue in Transactional Outbox (ADR-013)
		payload, err := json.Marshal(event)
		if err != nil {
			return fmt.Errorf("marshal outbox payload: %w", err)
		}

		priority := "NORMAL"
		if event.Severity == domain.SeverityCriticalFire {
			priority = "CRITICAL_FIRE"
		} else if event.Severity == domain.SeverityCritical {
			priority = "CRITICAL"
		}

		idempotencyKey := fmt.Sprintf("%s:%s", event.SiteID, event.EventID)

		outboxQuery := `
			INSERT INTO outbox (
				event_id, site_id, priority, destination_channel, payload_json, idempotency_key
			) VALUES ($1, $2, $3, $4, $5, $6)
			ON CONFLICT (idempotency_key) DO NOTHING`

		_, err = tx.ExecContext(ctx, outboxQuery,
			event.EventID, event.SiteID, priority, "WEBSOCKET", payload, idempotencyKey,
		)
		if err != nil {
			return fmt.Errorf("insert outbox: %w", err)
		}

		// If fire, trigger immediate unthrottled LISTEN/NOTIFY
		if priority == "CRITICAL_FIRE" {
			notifyQuery := fmt.Sprintf("NOTIFY outbox_fire, '%s'", idempotencyKey)
			_, _ = tx.ExecContext(ctx, notifyQuery)
		}
		return nil
	})
}

func (d *DB) GetEvents(ctx context.Context, siteID string, limit int, offset int) ([]*domain.Event, error) {
	var events []*domain.Event
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		query := `
			SELECT event_id, site_id, camera_id, COALESCE(zone_id, ''), event_type, severity,
			       occurred_at, received_at, model_id, model_version, rule_id, rule_version,
			       confidence, snapshot_rel_path, subject_status, state, COALESCE(dismissed_reason, ''), created_at
			FROM events
			ORDER BY occurred_at DESC
			LIMIT $1 OFFSET $2`

		rows, err := tx.QueryContext(ctx, query, limit, offset)
		if err != nil {
			return err
		}
		defer rows.Close()

		for rows.Next() {
			var e domain.Event
			var sev, st string
			if err := rows.Scan(
				&e.EventID, &e.SiteID, &e.CameraID, &e.ZoneID, &e.EventType, &sev,
				&e.OccurredAt, &e.ReceivedAt, &e.ModelID, &e.ModelVersion, &e.RuleID, &e.RuleVersion,
				&e.Confidence, &e.SnapshotRelPath, &e.SubjectStatus, &st, &e.DismissedReason, &e.CreatedAt,
			); err != nil {
				return err
			}
			e.Severity = domain.Severity(sev)
			e.State = domain.EventState(st)
			events = append(events, &e)
		}
		return nil
	})
	return events, err
}

func (d *DB) UpdateEventState(ctx context.Context, siteID, eventID string, occurredAt time.Time, newState domain.EventState, reason, userID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		// Lock the actual event key. Never substitute the action's wall-clock time.
		var event domain.Event
		var query = `SELECT occurred_at, state FROM events WHERE site_id = $1 AND event_id = $2`
		args := []interface{}{siteID, eventID}
		if !occurredAt.IsZero() {
			query += " AND occurred_at = $3"
			args = append(args, occurredAt)
		}
		query += " ORDER BY occurred_at DESC LIMIT 1 FOR UPDATE"
		if err := tx.QueryRowContext(ctx, query, args...).Scan(&event.OccurredAt, &event.State); err != nil {
			return err
		}
		if err := event.TransitionTo(newState, reason); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE events SET state=$1, dismissed_reason=$2
            WHERE site_id=$3 AND event_id=$4 AND occurred_at=$5`, string(newState), reason, siteID, eventID, event.OccurredAt); err != nil {
			return err
		}
		violationState := string(newState)
		if newState == domain.StateDismissed {
			violationState = "FALSE_POSITIVE"
		}
		_, err := tx.ExecContext(ctx, `UPDATE violations SET status=$1::varchar, notes=concat_ws(' | ', NULLIF(notes,''), NULLIF($2,'')), updated_at=NOW(),
            acknowledged_by=CASE WHEN $1::varchar='ACKNOWLEDGED' THEN $3 ELSE acknowledged_by END,
            acknowledged_at=CASE WHEN $1::varchar='ACKNOWLEDGED' THEN NOW() ELSE acknowledged_at END,
            resolved_by=CASE WHEN $1::varchar='RESOLVED' THEN $3 ELSE resolved_by END,
            resolved_at=CASE WHEN $1::varchar='RESOLVED' THEN NOW() ELSE resolved_at END
            WHERE site_id=$4 AND event_id=$5 AND event_occurred_at=$6`, violationState, reason, userID, siteID, eventID, event.OccurredAt)
		if err != nil {
			return err
		}

		// Log in incident_actions
		actionQuery := `
			INSERT INTO incident_actions (event_id, site_id, user_id, action_type, note)
			VALUES ($1, $2, $3, $4, $5)`
		_, err = tx.ExecContext(ctx, actionQuery, eventID, siteID, userID, string(newState), reason)
		return err
	})
}

func (d *DB) UpdateCameraHealth(ctx context.Context, siteID, cameraID string, online bool, fps float64, drops uint64) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		query := `
			INSERT INTO camera_health (site_id, camera_id, online, fps_decoded, dropped_frames, last_heartbeat_at)
			VALUES ($1, $2, $3, $4, $5, NOW())
			ON CONFLICT (site_id, camera_id) DO UPDATE SET
				online = EXCLUDED.online,
				fps_decoded = EXCLUDED.fps_decoded,
				dropped_frames = EXCLUDED.dropped_frames,
				last_heartbeat_at = NOW()`
		if _, err := tx.ExecContext(ctx, query, siteID, cameraID, online, fps, drops); err != nil {
			return err
		}
		if online {
			return recordHeartbeatBucket(ctx, tx, siteID, cameraID)
		}
		return nil
	})
}
