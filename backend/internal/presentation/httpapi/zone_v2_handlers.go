package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zonesv2"
)

// Zone Engine v2 payloads mirror ai-workers/worker/zones_v2 dataclasses
// field for field: floor points are [x, y] pairs in metres, zone and door
// ids are operator-chosen labels, and omitted tuning fields take the
// worker's defaults (hysteresis 0.3 m, dwell 2 s, loiter 10 s, tailgate
// window 1.5 s).

var floorZoneTypes = map[string]bool{
	"smoking_allowed": true, "smoking_forbidden": true, "restricted_entry": true,
	"ppe_required": true, "vehicle_only": true, "pedestrian_walkway": true, "loitering_watch": true,
}

const (
	maxFloorCoord   = 100_000.0 // metres or pixels; beyond this the number is a typo, not a plant
	maxPolygonPoint = 512
	maxScheduleWin  = 32
	maxCorresp      = 256
)

type scheduleWindowJSON struct {
	Days     *[]int `json:"days"`
	StartMin int    `json:"start_min"`
	EndMin   int    `json:"end_min"`
}

type zoneScheduleJSON struct {
	Windows []scheduleWindowJSON `json:"windows"`
}

type floorZoneJSON struct {
	ID          string            `json:"id"`
	Type        string            `json:"type"`
	Name        string            `json:"name"`
	Polygon     [][2]float64      `json:"polygon"`
	Schedule    *zoneScheduleJSON `json:"schedule"`
	HysteresisM *float64          `json:"hysteresis_m"`
	MinDwellSec *float64          `json:"min_dwell_sec"`
}

type lineSegmentJSON struct {
	A [2]float64 `json:"a"`
	B [2]float64 `json:"b"`
}

type floorDoorJSON struct {
	ID                string          `json:"id"`
	Name              string          `json:"name"`
	OuterLine         lineSegmentJSON `json:"outer_line"`
	InnerLine         lineSegmentJSON `json:"inner_line"`
	InsidePoint       [2]float64      `json:"inside_point"`
	LoiterSec         *float64        `json:"loiter_sec"`
	TailgateWindowSec *float64        `json:"tailgate_window_sec"`
	BadgeControlled   bool            `json:"badge_controlled"`
	// Kind and the dwell settings (migration 00037). Kind defaults to
	// entrance when absent, so door bodies written before kinds existed
	// keep decoding exactly as they did.
	Kind              string `json:"kind"`
	DwellThresholdMin *int   `json:"dwell_threshold_min"`
	DwellAlertInbox   bool   `json:"dwell_alert_inbox"`
}

type correspondenceJSON struct {
	Image [2]float64 `json:"image"`
	Floor [2]float64 `json:"floor"`
}

type calibrationJSON struct {
	CameraID        string               `json:"camera_id"`
	Correspondences []correspondenceJSON `json:"correspondences"`
}

func floorPoint(p [2]float64) ports.FloorPoint { return ports.FloorPoint{X: p[0], Y: p[1]} }

func pointPair(p ports.FloorPoint) [2]float64 { return [2]float64{p.X, p.Y} }

func validFloorCoord(v float64) bool {
	return !math.IsNaN(v) && !math.IsInf(v, 0) && math.Abs(v) <= maxFloorCoord
}

func validLabelID(id string) bool {
	return id != "" && len(id) <= 100 && plainLabel(id)
}

func (in *floorZoneJSON) toZone(pathID string) (ports.FloorZone, string) {
	z := ports.FloorZone{ID: in.ID, Type: in.Type, Name: in.Name}
	if pathID != "" {
		if in.ID != "" && in.ID != pathID {
			return z, "The id in the body does not match the id in the path."
		}
		z.ID = pathID
	}
	if !validLabelID(z.ID) {
		return z, "A zone id of 1-100 plain characters is required."
	}
	if !floorZoneTypes[z.Type] {
		return z, "Unknown zone type."
	}
	if len(z.Name) > 200 || !plainLabel(z.Name) {
		return z, "Zone name must be plain text of at most 200 characters."
	}
	if len(in.Polygon) < 3 || len(in.Polygon) > maxPolygonPoint {
		return z, "A zone polygon needs 3 to 512 points."
	}
	for _, p := range in.Polygon {
		if !validFloorCoord(p[0]) || !validFloorCoord(p[1]) {
			return z, "Polygon points must be finite floor coordinates in metres."
		}
		z.Polygon = append(z.Polygon, floorPoint(p))
	}
	if in.Schedule != nil {
		if len(in.Schedule.Windows) > maxScheduleWin {
			return z, "Too many schedule windows."
		}
		for _, w := range in.Schedule.Windows {
			win, msg := validScheduleWindow(w)
			if msg != "" {
				return z, msg
			}
			z.Schedule = append(z.Schedule, win)
		}
	}
	z.HysteresisM = 0.3
	if in.HysteresisM != nil {
		z.HysteresisM = *in.HysteresisM
	}
	z.MinDwellSec = 2.0
	if in.MinDwellSec != nil {
		z.MinDwellSec = *in.MinDwellSec
	}
	if z.HysteresisM < 0 || z.HysteresisM > 100 || z.MinDwellSec < 0 || z.MinDwellSec > 86400 {
		return z, "hysteresis_m and min_dwell_sec must be non-negative."
	}
	return z, ""
}

func validScheduleWindow(w scheduleWindowJSON) (ports.ZoneScheduleWindow, string) {
	win := ports.ZoneScheduleWindow{StartMin: w.StartMin, EndMin: w.EndMin}
	if w.StartMin < 0 || w.StartMin > 1439 || w.EndMin < 0 || w.EndMin > 1440 || w.StartMin == w.EndMin {
		return win, "Schedule times must be minutes since midnight, start before or wrapping past end."
	}
	if w.Days != nil {
		if len(*w.Days) > 7 {
			return win, "Schedule days must be weekday numbers 0 (Mon) to 6 (Sun)."
		}
		seen := map[int]bool{}
		for _, d := range *w.Days {
			if d < 0 || d > 6 || seen[d] {
				return win, "Schedule days must be weekday numbers 0 (Mon) to 6 (Sun), without repeats."
			}
			seen[d] = true
			win.Days = append(win.Days, d)
		}
	}
	return win, ""
}

func zoneOut(z ports.FloorZone) map[string]interface{} {
	poly := make([][2]float64, 0, len(z.Polygon))
	for _, p := range z.Polygon {
		poly = append(poly, pointPair(p))
	}
	windows := make([]map[string]interface{}, 0, len(z.Schedule))
	for _, w := range z.Schedule {
		var days interface{}
		if w.Days != nil {
			days = w.Days
		}
		windows = append(windows, map[string]interface{}{"days": days, "start_min": w.StartMin, "end_min": w.EndMin})
	}
	return map[string]interface{}{
		"id": z.ID, "type": z.Type, "name": z.Name, "polygon": poly,
		"schedule":     map[string]interface{}{"windows": windows},
		"hysteresis_m": z.HysteresisM, "min_dwell_sec": z.MinDwellSec,
	}
}

func (in *floorDoorJSON) toDoor(pathID string) (ports.FloorDoor, string) {
	d := ports.FloorDoor{ID: in.ID, Name: in.Name, BadgeControlled: in.BadgeControlled}
	if pathID != "" {
		if in.ID != "" && in.ID != pathID {
			return d, "The id in the body does not match the id in the path."
		}
		d.ID = pathID
	}
	if !validLabelID(d.ID) {
		return d, "A door id of 1-100 plain characters is required."
	}
	if len(d.Name) > 200 || !plainLabel(d.Name) {
		return d, "Door name must be plain text of at most 200 characters."
	}
	d.OuterA, d.OuterB = floorPoint(in.OuterLine.A), floorPoint(in.OuterLine.B)
	d.InnerA, d.InnerB = floorPoint(in.InnerLine.A), floorPoint(in.InnerLine.B)
	d.InsidePoint = floorPoint(in.InsidePoint)
	for _, p := range []ports.FloorPoint{d.OuterA, d.OuterB, d.InnerA, d.InnerB, d.InsidePoint} {
		if !validFloorCoord(p.X) || !validFloorCoord(p.Y) {
			return d, "Door points must be finite floor coordinates in metres."
		}
	}
	if math.Hypot(d.OuterB.X-d.OuterA.X, d.OuterB.Y-d.OuterA.Y) < 0.01 ||
		math.Hypot(d.InnerB.X-d.InnerA.X, d.InnerB.Y-d.InnerA.Y) < 0.01 {
		return d, "Each tripwire line needs two different endpoints."
	}
	d.LoiterSec = 10
	if in.LoiterSec != nil {
		d.LoiterSec = *in.LoiterSec
	}
	d.TailgateWindowSec = 1.5
	if in.TailgateWindowSec != nil {
		d.TailgateWindowSec = *in.TailgateWindowSec
	}
	// Kind and dwell settings. An absent kind is an entrance door (every
	// door saved before 00037). The dwell settings mean something only
	// on a dwell door: on any other kind they are cleared, never stored,
	// so a door's kind alone decides whether they apply; a dwell door
	// without a positive threshold is refused — a threshold-less dwell
	// door could never flag a stay, which is the door's whole purpose.
	d.Kind = in.Kind
	if d.Kind == "" {
		d.Kind = ports.DoorKindEntrance
	}
	switch d.Kind {
	case ports.DoorKindEntrance, ports.DoorKindRestricted:
		d.DwellThresholdMin = nil
		d.DwellAlertInbox = false
	case ports.DoorKindDwell:
		if in.DwellThresholdMin == nil || *in.DwellThresholdMin <= 0 {
			return d, "A dwell door needs a positive dwell_threshold_min."
		}
		d.DwellThresholdMin = in.DwellThresholdMin
		d.DwellAlertInbox = in.DwellAlertInbox
	default:
		return d, "Unknown door kind."
	}
	if d.LoiterSec < 0 || d.LoiterSec > 86400 || d.TailgateWindowSec < 0 || d.TailgateWindowSec > 3600 {
		return d, "loiter_sec and tailgate_window_sec must be non-negative."
	}
	return d, ""
}

func doorOut(d ports.FloorDoor) map[string]interface{} {
	kind := d.Kind
	if kind == "" {
		kind = ports.DoorKindEntrance
	}
	out := map[string]interface{}{
		"id":           d.ID,
		"name":         d.Name,
		"outer_line":   map[string]interface{}{"a": pointPair(d.OuterA), "b": pointPair(d.OuterB)},
		"inner_line":   map[string]interface{}{"a": pointPair(d.InnerA), "b": pointPair(d.InnerB)},
		"inside_point": pointPair(d.InsidePoint),
		"loiter_sec":   d.LoiterSec, "tailgate_window_sec": d.TailgateWindowSec,
		"badge_controlled": d.BadgeControlled,
		"kind":             kind,
	}
	if kind == ports.DoorKindDwell {
		var threshold interface{}
		if d.DwellThresholdMin != nil {
			threshold = *d.DwellThresholdMin
		}
		out["dwell_threshold_min"] = threshold
		out["dwell_alert_inbox"] = d.DwellAlertInbox
	}
	return out
}

// handleFloorZones serves /api/v1/sites/{site}/zones-v2[/{zone_id}].
func (s *Server) handleFloorZones(w http.ResponseWriter, r *http.Request, siteID string, rest []string) {
	if s.floorPlan == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Zone Engine v2 is not available.", nil)
		return
	}
	if len(rest) == 0 {
		switch r.Method {
		case http.MethodGet:
			zones, err := s.floorPlan.ListFloorZones(r.Context(), siteID)
			if err != nil {
				s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
				return
			}
			out := make([]map[string]interface{}, 0, len(zones))
			for _, z := range zones {
				out = append(out, zoneOut(z))
			}
			s.writeJSON(w, http.StatusOK, map[string]interface{}{"zones": out})
		case http.MethodPost:
			claims := s.requireAdmin(w, r)
			if claims == nil {
				return
			}
			var in floorZoneJSON
			if !s.decodeBody(w, r, &in) {
				return
			}
			z, msg := in.toZone("")
			if msg != "" {
				s.writeError(w, http.StatusBadRequest, "INVALID_ZONE", msg, nil)
				return
			}
			if err := s.floorPlan.CreateFloorZone(r.Context(), siteID, z); errors.Is(err, ports.ErrConflict) {
				s.writeError(w, http.StatusConflict, "ZONE_EXISTS", "A zone with this id already exists.", nil)
				return
			} else if err != nil {
				s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
				return
			}
			s.LogAuditAction(r.Context(), siteID, claims.UserID, "FLOOR_ZONE_CREATED", z.ID, map[string]interface{}{"zone_id": z.ID, "type": z.Type, "operator": claims.FullName})
			s.writeJSON(w, http.StatusCreated, map[string]interface{}{"zone": zoneOut(z)})
		default:
			w.Header().Set("Allow", "GET, POST")
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
		}
		return
	}
	if len(rest) > 1 {
		http.NotFound(w, r)
		return
	}
	zoneID := rest[0]
	switch r.Method {
	case http.MethodGet:
		z, err := s.floorPlan.FloorZone(r.Context(), siteID, zoneID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Zone not found.", nil)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"zone": zoneOut(z)})
	case http.MethodPut:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		var in floorZoneJSON
		if !s.decodeBody(w, r, &in) {
			return
		}
		z, msg := in.toZone(zoneID)
		if msg != "" {
			s.writeError(w, http.StatusBadRequest, "INVALID_ZONE", msg, nil)
			return
		}
		if err := s.floorPlan.PutFloorZone(r.Context(), siteID, z); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "FLOOR_ZONE_UPDATED", z.ID, map[string]interface{}{"zone_id": z.ID, "type": z.Type, "operator": claims.FullName})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"zone": zoneOut(z)})
	case http.MethodDelete:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		if err := s.floorPlan.DeleteFloorZone(r.Context(), siteID, zoneID); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "FLOOR_ZONE_DELETED", zoneID, map[string]interface{}{"zone_id": zoneID, "operator": claims.FullName})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
	default:
		w.Header().Set("Allow", "GET, PUT, DELETE")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

// handleFloorDoors serves /api/v1/sites/{site}/doors[/{door_id}].
func (s *Server) handleFloorDoors(w http.ResponseWriter, r *http.Request, siteID string, rest []string) {
	if s.floorPlan == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Zone Engine v2 is not available.", nil)
		return
	}
	if len(rest) == 0 {
		switch r.Method {
		case http.MethodGet:
			doors, err := s.floorPlan.ListFloorDoors(r.Context(), siteID)
			if err != nil {
				s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
				return
			}
			out := make([]map[string]interface{}, 0, len(doors))
			for _, d := range doors {
				out = append(out, doorOut(d))
			}
			s.writeJSON(w, http.StatusOK, map[string]interface{}{"doors": out})
		case http.MethodPost:
			claims := s.requireAdmin(w, r)
			if claims == nil {
				return
			}
			var in floorDoorJSON
			if !s.decodeBody(w, r, &in) {
				return
			}
			d, msg := in.toDoor("")
			if msg != "" {
				s.writeError(w, http.StatusBadRequest, "INVALID_DOOR", msg, nil)
				return
			}
			if err := s.floorPlan.CreateFloorDoor(r.Context(), siteID, d); errors.Is(err, ports.ErrConflict) {
				s.writeError(w, http.StatusConflict, "DOOR_EXISTS", "A door with this id already exists.", nil)
				return
			} else if err != nil {
				s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
				return
			}
			s.LogAuditAction(r.Context(), siteID, claims.UserID, "FLOOR_DOOR_CREATED", d.ID, map[string]interface{}{"door_id": d.ID, "operator": claims.FullName})
			s.writeJSON(w, http.StatusCreated, map[string]interface{}{"door": doorOut(d)})
		default:
			w.Header().Set("Allow", "GET, POST")
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
		}
		return
	}
	if len(rest) > 1 {
		http.NotFound(w, r)
		return
	}
	doorID := rest[0]
	switch r.Method {
	case http.MethodGet:
		d, err := s.floorPlan.FloorDoor(r.Context(), siteID, doorID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Door not found.", nil)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"door": doorOut(d)})
	case http.MethodPut:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		var in floorDoorJSON
		if !s.decodeBody(w, r, &in) {
			return
		}
		d, msg := in.toDoor(doorID)
		if msg != "" {
			s.writeError(w, http.StatusBadRequest, "INVALID_DOOR", msg, nil)
			return
		}
		if err := s.floorPlan.PutFloorDoor(r.Context(), siteID, d); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "FLOOR_DOOR_UPDATED", d.ID, map[string]interface{}{"door_id": d.ID, "operator": claims.FullName})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"door": doorOut(d)})
	case http.MethodDelete:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		if err := s.floorPlan.DeleteFloorDoor(r.Context(), siteID, doorID); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "FLOOR_DOOR_DELETED", doorID, map[string]interface{}{"door_id": doorID, "operator": claims.FullName})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
	default:
		w.Header().Set("Allow", "GET, PUT, DELETE")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

// pointsDegenerate reports whether a point set cannot anchor a homography:
// all points identical or all on one line.
func pointsDegenerate(pts []ports.FloorPoint) bool {
	if len(pts) == 0 {
		return true
	}
	p0 := pts[0]
	far, maxDist := 0, 0.0
	for i, p := range pts {
		if d := math.Hypot(p.X-p0.X, p.Y-p0.Y); d > maxDist {
			far, maxDist = i, d
		}
	}
	if maxDist == 0 {
		return true
	}
	dx, dy := pts[far].X-p0.X, pts[far].Y-p0.Y
	maxPerp := 0.0
	for _, p := range pts {
		perp := math.Abs((p.X-p0.X)*dy-(p.Y-p0.Y)*dx) / maxDist
		if perp > maxPerp {
			maxPerp = perp
		}
	}
	return maxPerp <= 1e-6*maxDist
}

// handleCameraCalibration reads, sets (admin) or clears (admin) the
// image<->floor calibration of one camera.
func (s *Server) handleCameraCalibration(w http.ResponseWriter, r *http.Request, siteID, cameraID string) {
	if s.floorPlan == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Zone Engine v2 is not available.", nil)
		return
	}
	switch r.Method {
	case http.MethodGet:
		cal, err := s.floorPlan.Calibration(r.Context(), siteID, cameraID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeJSON(w, http.StatusOK, map[string]interface{}{"calibration": nil})
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"calibration": calibrationOut(cal)})
	case http.MethodPut:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		var in calibrationJSON
		if !s.decodeBody(w, r, &in) {
			return
		}
		cal, msg := in.toCalibration(cameraID)
		if msg != "" {
			s.writeError(w, http.StatusBadRequest, "INVALID_CALIBRATION", msg, nil)
			return
		}
		if err := s.floorPlan.SetCalibration(r.Context(), siteID, cameraID, cal); errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Camera not found.", nil)
			return
		} else if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "CAMERA_CALIBRATION_SET", cameraID, map[string]interface{}{"camera_id": cameraID, "correspondences": len(cal.Correspondences), "operator": claims.FullName})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"calibration": calibrationOut(cal)})
	case http.MethodDelete:
		claims := s.requireAdmin(w, r)
		if claims == nil {
			return
		}
		if err := s.floorPlan.DeleteCalibration(r.Context(), siteID, cameraID); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "CAMERA_CALIBRATION_CLEARED", cameraID, map[string]interface{}{"camera_id": cameraID, "operator": claims.FullName})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"calibration": nil})
	default:
		w.Header().Set("Allow", "GET, PUT, DELETE")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

func (in *calibrationJSON) toCalibration(cameraID string) (ports.CameraCalibration, string) {
	cal := ports.CameraCalibration{CameraID: cameraID}
	if len(in.Correspondences) < 4 || len(in.Correspondences) > maxCorresp {
		return cal, "A calibration needs 4 to 256 image/floor correspondences."
	}
	var imagePts, floorPts []ports.FloorPoint
	for _, c := range in.Correspondences {
		ip, fp := floorPoint(c.Image), floorPoint(c.Floor)
		if ip.X < 0 || ip.Y < 0 || !validFloorCoord(ip.X) || !validFloorCoord(ip.Y) ||
			!validFloorCoord(fp.X) || !validFloorCoord(fp.Y) {
			return cal, "Correspondences must be finite, with image points inside the picture."
		}
		imagePts = append(imagePts, ip)
		floorPts = append(floorPts, fp)
		cal.Correspondences = append(cal.Correspondences, ports.FloorCorrespondence{Image: ip, Floor: fp})
	}
	if pointsDegenerate(imagePts) || pointsDegenerate(floorPts) {
		return cal, "Correspondences must not be identical or collinear; spread them over the view."
	}
	return cal, ""
}

// calibrationGeometry recomputes the calibration's homography from its
// stored correspondences with the worker's own algorithm (Hartley-
// normalised DLT, domain/zonesv2) and summarises how well the matrix
// reproduces the entered floor positions. ok is false when the stored
// points cannot anchor a homography (fewer than four, identical,
// collinear, or otherwise degenerate) — the calibration itself is still
// served, with null geometry, never an error.
func calibrationGeometry(cal ports.CameraCalibration) (zonesv2.Matrix3, float64, float64, bool) {
	var h zonesv2.Matrix3
	if len(cal.Correspondences) < zonesv2.MinCorrespondences {
		return h, 0, 0, false
	}
	image := make([]ports.FloorPoint, len(cal.Correspondences))
	floor := make([]ports.FloorPoint, len(cal.Correspondences))
	for i, c := range cal.Correspondences {
		image[i], floor[i] = c.Image, c.Floor
	}
	var err error
	if h, err = zonesv2.EstimateHomography(image, floor); err != nil {
		return h, 0, 0, false
	}
	rms, maxErr, err := zonesv2.Reprojection(h, cal.Correspondences)
	if err != nil {
		return h, 0, 0, false
	}
	return h, rms, maxErr, true
}

func calibrationOut(cal ports.CameraCalibration) map[string]interface{} {
	pairs := make([]map[string]interface{}, 0, len(cal.Correspondences))
	for _, c := range cal.Correspondences {
		pairs = append(pairs, map[string]interface{}{"image": pointPair(c.Image), "floor": pointPair(c.Floor)})
	}
	out := map[string]interface{}{
		"camera_id": cal.CameraID, "correspondences": pairs,
		"homography": nil, "reprojection": nil,
	}
	if h, rms, maxErr, ok := calibrationGeometry(cal); ok {
		rows := make([][3]float64, 3)
		for i := 0; i < 3; i++ {
			rows[i] = h[i]
		}
		out["homography"] = rows
		out["reprojection"] = map[string]interface{}{
			"rms_m": rms, "max_m": maxErr, "points": len(cal.Correspondences),
		}
	}
	return out
}

// decodeBody decodes a strict JSON body (unknown fields refused, size
// capped) and answers INVALID_BODY on failure.
func (s *Server) decodeBody(w http.ResponseWriter, r *http.Request, dst interface{}) bool {
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "The request body is not valid JSON for this resource.", nil)
		return false
	}
	return true
}
