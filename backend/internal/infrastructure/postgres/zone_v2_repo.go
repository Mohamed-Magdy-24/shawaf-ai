package postgres

import (
	"context"
	"database/sql"
	"encoding/json"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

var _ ports.ZoneV2Store = (*DB)(nil)

// Floor points travel as JSON arrays [x, y], the worker's tuple shape.
type floorPointJSON [2]float64

func pointJSON(p ports.FloorPoint) floorPointJSON { return floorPointJSON{p.X, p.Y} }

func pointFromJSON(p floorPointJSON) ports.FloorPoint { return ports.FloorPoint{X: p[0], Y: p[1]} }

type scheduleWindowJSON struct {
	Days     []int `json:"days"`
	StartMin int   `json:"start_min"`
	EndMin   int   `json:"end_min"`
}

type lineJSON struct {
	A floorPointJSON `json:"a"`
	B floorPointJSON `json:"b"`
}

type correspondenceJSON struct {
	Image floorPointJSON `json:"image"`
	Floor floorPointJSON `json:"floor"`
}

func zoneRow(z ports.FloorZone) (polygon, schedule []byte, err error) {
	poly := make([]floorPointJSON, 0, len(z.Polygon))
	for _, p := range z.Polygon {
		poly = append(poly, pointJSON(p))
	}
	if polygon, err = json.Marshal(poly); err != nil {
		return nil, nil, err
	}
	windows := make([]scheduleWindowJSON, 0, len(z.Schedule))
	for _, w := range z.Schedule {
		windows = append(windows, scheduleWindowJSON{Days: w.Days, StartMin: w.StartMin, EndMin: w.EndMin})
	}
	schedule, err = json.Marshal(windows)
	return polygon, schedule, err
}

func scanZone(row interface {
	Scan(dest ...interface{}) error
}) (ports.FloorZone, error) {
	var z ports.FloorZone
	var polygon, schedule []byte
	if err := row.Scan(&z.ID, &z.Type, &z.Name, &polygon, &schedule, &z.HysteresisM, &z.MinDwellSec); err != nil {
		if err == sql.ErrNoRows {
			return z, ports.ErrNotFound
		}
		return z, err
	}
	var poly []floorPointJSON
	if err := json.Unmarshal(polygon, &poly); err != nil {
		return z, err
	}
	for _, p := range poly {
		z.Polygon = append(z.Polygon, pointFromJSON(p))
	}
	var windows []scheduleWindowJSON
	if err := json.Unmarshal(schedule, &windows); err != nil {
		return z, err
	}
	for _, w := range windows {
		z.Schedule = append(z.Schedule, ports.ZoneScheduleWindow{Days: w.Days, StartMin: w.StartMin, EndMin: w.EndMin})
	}
	return z, nil
}

const floorZoneColumns = `zone_id, type, name, polygon, schedule, hysteresis_m, min_dwell_sec`

func (d *DB) ListFloorZones(ctx context.Context, siteID string) ([]ports.FloorZone, error) {
	var out []ports.FloorZone
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT `+floorZoneColumns+` FROM floor_zones WHERE site_id=$1 ORDER BY zone_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			z, err := scanZone(rows)
			if err != nil {
				return err
			}
			out = append(out, z)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) FloorZone(ctx context.Context, siteID, zoneID string) (ports.FloorZone, error) {
	var z ports.FloorZone
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var err error
		z, err = scanZone(tx.QueryRow(`SELECT `+floorZoneColumns+` FROM floor_zones WHERE site_id=$1 AND zone_id=$2`, siteID, zoneID))
		return err
	})
	return z, err
}

func (d *DB) CreateFloorZone(ctx context.Context, siteID string, z ports.FloorZone) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		polygon, schedule, err := zoneRow(z)
		if err != nil {
			return err
		}
		res, err := tx.Exec(`INSERT INTO floor_zones (site_id, zone_id, type, name, polygon, schedule, hysteresis_m, min_dwell_sec, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,now()) ON CONFLICT (site_id, zone_id) DO NOTHING`,
			siteID, z.ID, z.Type, z.Name, polygon, schedule, z.HysteresisM, z.MinDwellSec)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrConflict
		}
		return nil
	})
}

func (d *DB) PutFloorZone(ctx context.Context, siteID string, z ports.FloorZone) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		polygon, schedule, err := zoneRow(z)
		if err != nil {
			return err
		}
		_, err = tx.Exec(`INSERT INTO floor_zones (site_id, zone_id, type, name, polygon, schedule, hysteresis_m, min_dwell_sec, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,now())
			ON CONFLICT (site_id, zone_id) DO UPDATE SET type=EXCLUDED.type, name=EXCLUDED.name, polygon=EXCLUDED.polygon,
				schedule=EXCLUDED.schedule, hysteresis_m=EXCLUDED.hysteresis_m, min_dwell_sec=EXCLUDED.min_dwell_sec, updated_at=now()`,
			siteID, z.ID, z.Type, z.Name, polygon, schedule, z.HysteresisM, z.MinDwellSec)
		return err
	})
}

func (d *DB) DeleteFloorZone(ctx context.Context, siteID, zoneID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		// Role matrix cells for the zone go with it, in the same
		// transaction: a dangling rule must never reach the worker.
		if _, err := tx.ExecContext(ctx, `DELETE FROM role_zone_rules WHERE site_id=$1 AND zone_id=$2`, siteID, zoneID); err != nil {
			return err
		}
		_, err := tx.Exec(`DELETE FROM floor_zones WHERE site_id=$1 AND zone_id=$2`, siteID, zoneID)
		return err
	})
}

func doorRow(d ports.FloorDoor) (outer, inner, inside []byte, err error) {
	if outer, err = json.Marshal(lineJSON{A: pointJSON(d.OuterA), B: pointJSON(d.OuterB)}); err != nil {
		return nil, nil, nil, err
	}
	if inner, err = json.Marshal(lineJSON{A: pointJSON(d.InnerA), B: pointJSON(d.InnerB)}); err != nil {
		return nil, nil, nil, err
	}
	inside, err = json.Marshal(pointJSON(d.InsidePoint))
	return outer, inner, inside, err
}

func scanDoor(row interface {
	Scan(dest ...interface{}) error
}) (ports.FloorDoor, error) {
	var d ports.FloorDoor
	var outer, inner, inside []byte
	var threshold sql.NullInt64
	if err := row.Scan(&d.ID, &d.Name, &outer, &inner, &inside, &d.LoiterSec, &d.TailgateWindowSec, &d.BadgeControlled,
		&d.Kind, &threshold, &d.DwellAlertInbox); err != nil {
		if err == sql.ErrNoRows {
			return d, ports.ErrNotFound
		}
		return d, err
	}
	var ol, il lineJSON
	var ip floorPointJSON
	if err := json.Unmarshal(outer, &ol); err != nil {
		return d, err
	}
	if err := json.Unmarshal(inner, &il); err != nil {
		return d, err
	}
	if err := json.Unmarshal(inside, &ip); err != nil {
		return d, err
	}
	d.OuterA, d.OuterB = pointFromJSON(ol.A), pointFromJSON(ol.B)
	d.InnerA, d.InnerB = pointFromJSON(il.A), pointFromJSON(il.B)
	d.InsidePoint = pointFromJSON(ip)
	if threshold.Valid {
		v := int(threshold.Int64)
		d.DwellThresholdMin = &v
	}
	return d, nil
}

const floorDoorColumns = `door_id, name, outer_line, inner_line, inside_point, loiter_sec, tailgate_window_sec, badge_controlled, kind, dwell_threshold_min, dwell_alert_inbox`

// doorKindArgs flattens a door's kind fields for the INSERTs: the kind
// defaults to entrance, and the dwell settings are stored only on dwell
// doors (the handlers enforce the same rule on the way in).
func doorKindArgs(d ports.FloorDoor) (string, interface{}, bool) {
	kind := d.Kind
	if kind == "" {
		kind = ports.DoorKindEntrance
	}
	if kind != ports.DoorKindDwell {
		return kind, nil, false
	}
	var threshold interface{}
	if d.DwellThresholdMin != nil {
		threshold = *d.DwellThresholdMin
	}
	return kind, threshold, d.DwellAlertInbox
}

func (d *DB) ListFloorDoors(ctx context.Context, siteID string) ([]ports.FloorDoor, error) {
	var out []ports.FloorDoor
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT `+floorDoorColumns+` FROM floor_doors WHERE site_id=$1 ORDER BY door_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			door, err := scanDoor(rows)
			if err != nil {
				return err
			}
			out = append(out, door)
		}
		return rows.Err()
	})
	return out, err
}

func (d *DB) FloorDoor(ctx context.Context, siteID, doorID string) (ports.FloorDoor, error) {
	var door ports.FloorDoor
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var err error
		door, err = scanDoor(tx.QueryRow(`SELECT `+floorDoorColumns+` FROM floor_doors WHERE site_id=$1 AND door_id=$2`, siteID, doorID))
		return err
	})
	return door, err
}

func (d *DB) CreateFloorDoor(ctx context.Context, siteID string, door ports.FloorDoor) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		outer, inner, inside, err := doorRow(door)
		if err != nil {
			return err
		}
		kind, threshold, alertInbox := doorKindArgs(door)
		res, err := tx.Exec(`INSERT INTO floor_doors (site_id, door_id, name, outer_line, inner_line, inside_point, loiter_sec, tailgate_window_sec, badge_controlled, kind, dwell_threshold_min, dwell_alert_inbox, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,now()) ON CONFLICT (site_id, door_id) DO NOTHING`,
			siteID, door.ID, door.Name, outer, inner, inside, door.LoiterSec, door.TailgateWindowSec, door.BadgeControlled, kind, threshold, alertInbox)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ports.ErrConflict
		}
		return nil
	})
}

func (d *DB) PutFloorDoor(ctx context.Context, siteID string, door ports.FloorDoor) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		outer, inner, inside, err := doorRow(door)
		if err != nil {
			return err
		}
		kind, threshold, alertInbox := doorKindArgs(door)
		_, err = tx.Exec(`INSERT INTO floor_doors (site_id, door_id, name, outer_line, inner_line, inside_point, loiter_sec, tailgate_window_sec, badge_controlled, kind, dwell_threshold_min, dwell_alert_inbox, updated_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,now())
			ON CONFLICT (site_id, door_id) DO UPDATE SET name=EXCLUDED.name, outer_line=EXCLUDED.outer_line, inner_line=EXCLUDED.inner_line,
				inside_point=EXCLUDED.inside_point, loiter_sec=EXCLUDED.loiter_sec, tailgate_window_sec=EXCLUDED.tailgate_window_sec,
				badge_controlled=EXCLUDED.badge_controlled, kind=EXCLUDED.kind, dwell_threshold_min=EXCLUDED.dwell_threshold_min,
				dwell_alert_inbox=EXCLUDED.dwell_alert_inbox, updated_at=now()`,
			siteID, door.ID, door.Name, outer, inner, inside, door.LoiterSec, door.TailgateWindowSec, door.BadgeControlled, kind, threshold, alertInbox)
		return err
	})
}

func (d *DB) DeleteFloorDoor(ctx context.Context, siteID, doorID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, err := tx.Exec(`DELETE FROM floor_doors WHERE site_id=$1 AND door_id=$2`, siteID, doorID)
		return err
	})
}

func (d *DB) Calibration(ctx context.Context, siteID, cameraID string) (ports.CameraCalibration, error) {
	cal := ports.CameraCalibration{CameraID: cameraID}
	err := d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		var raw []byte
		if err := tx.QueryRow(`SELECT correspondences FROM camera_calibrations WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID).Scan(&raw); err != nil {
			if err == sql.ErrNoRows {
				return ports.ErrNotFound
			}
			return err
		}
		var pairs []correspondenceJSON
		if err := json.Unmarshal(raw, &pairs); err != nil {
			return err
		}
		for _, p := range pairs {
			cal.Correspondences = append(cal.Correspondences, ports.FloorCorrespondence{Image: pointFromJSON(p.Image), Floor: pointFromJSON(p.Floor)})
		}
		return nil
	})
	return cal, err
}

func (d *DB) SetCalibration(ctx context.Context, siteID, cameraID string, cal ports.CameraCalibration) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		if err := cameraInSite(tx, siteID, cameraID); err != nil {
			return err
		}
		pairs := make([]correspondenceJSON, 0, len(cal.Correspondences))
		for _, c := range cal.Correspondences {
			pairs = append(pairs, correspondenceJSON{Image: pointJSON(c.Image), Floor: pointJSON(c.Floor)})
		}
		raw, err := json.Marshal(pairs)
		if err != nil {
			return err
		}
		_, err = tx.Exec(`INSERT INTO camera_calibrations (site_id, camera_id, correspondences, updated_at) VALUES ($1,$2,$3,now())
			ON CONFLICT (site_id, camera_id) DO UPDATE SET correspondences=EXCLUDED.correspondences, updated_at=now()`,
			siteID, cameraID, raw)
		return err
	})
}

func (d *DB) DeleteCalibration(ctx context.Context, siteID, cameraID string) error {
	return d.WithSiteTx(ctx, siteID, func(tx *sql.Tx) error {
		_, err := tx.Exec(`DELETE FROM camera_calibrations WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID)
		return err
	})
}
