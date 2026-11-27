package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

const maxAreaPoints = 12

// validArea needs 3 to 12 corners inside the picture that enclose a real area (not a line).
func validArea(pts []ports.Point) bool {
	if len(pts) < 3 || len(pts) > maxAreaPoints {
		return false
	}
	for _, p := range pts {
		if math.IsNaN(p.X) || math.IsNaN(p.Y) || p.X < 0 || p.X > 1 || p.Y < 0 || p.Y > 1 {
			return false
		}
	}
	var a float64
	for i := range pts {
		j := (i + 1) % len(pts)
		a += pts[i].X*pts[j].Y - pts[j].X*pts[i].Y
	}
	return math.Abs(a)/2 >= 0.002 // at least 0.2% of the picture
}

func pointsView(pts []ports.Point) [][2]float64 {
	out := make([][2]float64, 0, len(pts))
	for _, p := range pts {
		out = append(out, [2]float64{p.X, p.Y})
	}
	return out
}

// handleEdgeKeepClear gives the worker the keep-clear area of one camera (shared-secret auth).
func (s *Server) handleEdgeKeepClear(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	site, cam := r.URL.Query().Get("site_id"), r.URL.Query().Get("camera_id")
	if _, err := uuid.Parse(site); err != nil || cam == "" || len(cam) > 100 {
		http.Error(w, `{"error":"invalid query"}`, http.StatusBadRequest)
		return
	}
	if s.areas == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": nil})
		return
	}
	pts, err := s.areas.Area(r.Context(), site, cam, ports.AreaKeepClear)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": nil})
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": pointsView(pts)})
}

// handleCameraKeepClear reads, sets (admin) or clears (admin) the keep-clear area of one camera.
func (s *Server) handleCameraKeepClear(w http.ResponseWriter, r *http.Request, siteID, cameraID string) {
	if s.areas == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Keep-clear areas are not available.", nil)
		return
	}
	switch r.Method {
	case http.MethodGet:
		pts, err := s.areas.Area(r.Context(), siteID, cameraID, ports.AreaKeepClear)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": nil})
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": pointsView(pts)})
	case http.MethodPut:
		if s.requireAdmin(w, r) == nil {
			return
		}
		var in struct {
			Area [][2]float64 `json:"area"`
		}
		dec := json.NewDecoder(io.LimitReader(r.Body, 2<<10))
		dec.DisallowUnknownFields()
		if dec.Decode(&in) != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send area as a list of [x, y] corners.", nil)
			return
		}
		pts := make([]ports.Point, 0, len(in.Area))
		for _, p := range in.Area {
			pts = append(pts, ports.Point{X: p[0], Y: p[1]})
		}
		if !validArea(pts) {
			s.writeError(w, http.StatusBadRequest, "INVALID_AREA", "Draw 3 to 12 corners inside the picture that enclose a real area.", nil)
			return
		}
		if err := s.areas.SetArea(r.Context(), siteID, cameraID, ports.AreaKeepClear, pts); errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Camera not found.", nil)
			return
		} else if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": pointsView(pts)})
	case http.MethodDelete:
		if s.requireAdmin(w, r) == nil {
			return
		}
		if err := s.areas.DeleteArea(r.Context(), siteID, cameraID, ports.AreaKeepClear); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"area": nil})
	default:
		w.Header().Set("Allow", "GET, PUT, DELETE")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}
