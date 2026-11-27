package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
)

// Restricted zone per camera, drawn by an operator on the live video and stored in the zones
// table as a GeoJSON polygon in NORMALISED coordinates (0..1 of the frame, so it is
// independent of stream resolution). No zone row means no intrusion alerts for that camera.

type zonePoint [2]float64

const restrictedRisk = "RESTRICTED_AREA"

func restrictedZoneID(cameraID string) string {
	sum := sha256.Sum256([]byte(cameraID))
	return "rz-" + hex.EncodeToString(sum[:8])
}

var errInvalidZone = errors.New("invalid zone")

func validateZone(points []zonePoint) error {
	if len(points) < 3 || len(points) > 64 {
		return errInvalidZone
	}
	area := 0.0
	for i, p := range points {
		if math.IsNaN(p[0]) || math.IsNaN(p[1]) || p[0] < 0 || p[0] > 1 || p[1] < 0 || p[1] > 1 {
			return errInvalidZone
		}
		q := points[(i+1)%len(points)]
		area += p[0]*q[1] - q[0]*p[1]
	}
	if math.Abs(area)/2 < 0.0005 {
		return errInvalidZone
	}
	return nil
}

func zoneToGeoJSON(points []zonePoint) ([]byte, error) {
	ring := make([][]float64, 0, len(points)+1)
	for _, p := range points {
		ring = append(ring, []float64{p[0], p[1]})
	}
	ring = append(ring, []float64{points[0][0], points[0][1]})
	return json.Marshal(map[string]interface{}{"type": "Polygon", "coordinates": [][][]float64{ring}})
}

func zoneFromGeoJSON(raw []byte) []zonePoint {
	var g struct {
		Coordinates [][][]float64 `json:"coordinates"`
	}
	if json.Unmarshal(raw, &g) != nil || len(g.Coordinates) == 0 {
		return nil
	}
	ring := g.Coordinates[0]
	if len(ring) > 1 && ring[0][0] == ring[len(ring)-1][0] && ring[0][1] == ring[len(ring)-1][1] {
		ring = ring[:len(ring)-1]
	}
	out := make([]zonePoint, 0, len(ring))
	for _, p := range ring {
		if len(p) == 2 {
			out = append(out, zonePoint{p[0], p[1]})
		}
	}
	if validateZone(out) != nil {
		return nil
	}
	return out
}

// loadCameraZone returns the stored restricted zone for a camera, or nil when none is drawn.
func (s *Server) loadCameraZone(r *http.Request, site, cameraID string) ([]zonePoint, string, error) {
	return s.loadCameraZoneCtx(r.Context(), site, cameraID)
}

func (s *Server) loadCameraZoneCtx(ctx context.Context, site, cameraID string) ([]zonePoint, string, error) {
	if s.cameraAdmin == nil {
		return nil, "", errors.New("camera store unavailable")
	}
	raw, zoneID, found, err := s.cameraAdmin.GetZone(ctx, site, cameraID, restrictedRisk)
	if err != nil {
		return nil, "", err
	}
	if !found {
		return nil, "", nil
	}
	return zoneFromGeoJSON(raw), zoneID, nil
}

func zonePayload(points []zonePoint) []interface{} {
	out := make([]interface{}, 0, len(points))
	for _, p := range points {
		out = append(out, []float64{p[0], p[1]})
	}
	return out
}

// workerZoneFields are the polygon and zone id sent to the worker when a camera starts.
func (s *Server) workerZoneFields(r *http.Request, site, cameraID string) map[string]interface{} {
	return s.workerZoneFieldsCtx(r.Context(), site, cameraID)
}

func (s *Server) workerZoneFieldsCtx(ctx context.Context, site, cameraID string) map[string]interface{} {
	points, zoneID, err := s.loadCameraZoneCtx(ctx, site, cameraID)
	if err != nil || len(points) == 0 {
		return map[string]interface{}{"polygon": []interface{}{}, "zone_id": ""}
	}
	return map[string]interface{}{"polygon": zonePayload(points), "zone_id": zoneID}
}

func (s *Server) handleCameraZone(w http.ResponseWriter, r *http.Request, site, cameraID string) {
	if s.cameraAdmin == nil {
		s.writeError(w, 503, "DATABASE_UNAVAILABLE", "Camera registry unavailable", nil)
		return
	}
	exists, existsErr := s.cameraAdmin.CameraExists(r.Context(), site, cameraID)
	if existsErr != nil || !exists {
		s.writeError(w, 404, "CAMERA_NOT_FOUND", "Camera does not exist in selected site", nil)
		return
	}
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	switch r.Method {
	case "GET":
		points, _, err := s.loadCameraZone(r, site, cameraID)
		if err != nil {
			s.writeError(w, 500, "ZONE_READ_FAILED", "Zone could not be read", nil)
			return
		}
		s.writeJSON(w, 200, map[string]interface{}{"has_zone": len(points) > 0, "polygon": zonePayload(points)})
	case "PUT", "DELETE":
		if claims == nil || (claims.Role != "admin" && claims.Role != "operator") {
			s.writeError(w, 403, "FORBIDDEN", "Zone management permission required", nil)
			return
		}
		var points []zonePoint
		if r.Method == "PUT" {
			var in struct {
				Polygon []zonePoint `json:"polygon"`
			}
			if json.NewDecoder(io.LimitReader(r.Body, 16384)).Decode(&in) != nil || validateZone(in.Polygon) != nil {
				s.writeError(w, 400, "INVALID_ZONE", "Draw at least 3 points inside the frame that enclose a visible area", nil)
				return
			}
			points = in.Polygon
		}
		zoneID := restrictedZoneID(cameraID)
		var err error
		if r.Method == "DELETE" {
			err = s.cameraAdmin.DeleteZone(r.Context(), site, cameraID, restrictedRisk)
		} else if geo, e := zoneToGeoJSON(points); e != nil {
			err = e
		} else {
			err = s.cameraAdmin.SaveZone(r.Context(), site, zoneID, cameraID, restrictedRisk, geo)
		}
		if err != nil {
			s.writeError(w, 500, "ZONE_SAVE_FAILED", "Zone could not be saved", nil)
			return
		}
		// Push to the running worker so the change applies without a restart.
		push := map[string]interface{}{"site_id": site, "camera_id": cameraID, "polygon": []interface{}{}, "zone_id": ""}
		if r.Method == "PUT" {
			push["polygon"] = zonePayload(points)
			push["zone_id"] = zoneID
		}
		result, status := s.workerRequest(r.Context(), "POST", "/cameras/zone", push)
		workerState := "worker_unreachable"
		if status == 200 {
			workerState = "not_running"
			if result["status"] == "zone_applied" {
				workerState = "applied_to_running_camera"
			}
		}
		s.writeJSON(w, 200, map[string]interface{}{"ok": true, "has_zone": len(points) > 0, "polygon": zonePayload(points), "worker": workerState})
	default:
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "GET, PUT or DELETE required", nil)
	}
}
