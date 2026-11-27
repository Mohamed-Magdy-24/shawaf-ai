package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"strconv"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zoneshift"
)

const gateBucket = 5 * time.Minute

func validGateLine(l ports.GateLine) bool {
	for _, v := range []float64{l.X1, l.Y1, l.X2, l.Y2} {
		if math.IsNaN(v) || v < 0 || v > 1 {
			return false
		}
	}
	return math.Hypot(l.X2-l.X1, l.Y2-l.Y1) >= 0.05 // a line shorter than 5% of the picture cannot be crossed on purpose
}

// handleEdgeGateLine gives the worker the counting line of one camera (shared-secret auth).
func (s *Server) handleEdgeGateLine(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	site, cam := r.URL.Query().Get("site_id"), r.URL.Query().Get("camera_id")
	if _, err := uuid.Parse(site); err != nil || cam == "" || len(cam) > 100 {
		http.Error(w, `{"error":"invalid query"}`, http.StatusBadRequest)
		return
	}
	if s.gates == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": nil})
		return
	}
	l, err := s.gates.GateLine(r.Context(), site, cam)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": nil})
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": []float64{l.X1, l.Y1, l.X2, l.Y2}})
}

// handleEdgeGateCrossings receives in/out counts from the worker (shared-secret auth).
func (s *Server) handleEdgeGateCrossings(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.gates == nil {
		http.Error(w, `{"error":"gate counts unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		SiteID   string `json:"site_id"`
		CameraID string `json:"camera_id"`
		In       int    `json:"in"`
		Out      int    `json:"out"`
		BatchID  string `json:"batch_id"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<10)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(req.SiteID); err != nil || req.CameraID == "" || len(req.CameraID) > 100 ||
		req.In < 0 || req.Out < 0 || req.In > 10000 || req.Out > 10000 || req.In+req.Out == 0 || !validBatchID(req.BatchID) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	err := s.gates.RecordGate(ports.WithBatchID(r.Context(), req.BatchID), req.SiteID, req.CameraID, time.Now().UTC().Truncate(gateBucket), req.In, req.Out)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"unknown camera"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": true})
}

// handleCameraGateLine reads, sets (admin) or clears (admin) the counting line of one camera.
func (s *Server) handleCameraGateLine(w http.ResponseWriter, r *http.Request, siteID, cameraID string) {
	if s.gates == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Gate counting is not available.", nil)
		return
	}
	switch r.Method {
	case http.MethodGet:
		l, err := s.gates.GateLine(r.Context(), siteID, cameraID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": nil})
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": []float64{l.X1, l.Y1, l.X2, l.Y2}})
	case http.MethodPut:
		if s.requireAdmin(w, r) == nil {
			return
		}
		var in struct {
			Line []float64 `json:"line"`
		}
		dec := json.NewDecoder(io.LimitReader(r.Body, 1<<10))
		dec.DisallowUnknownFields()
		if dec.Decode(&in) != nil || len(in.Line) != 4 {
			s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send line as [x1, y1, x2, y2].", nil)
			return
		}
		l := ports.GateLine{X1: in.Line[0], Y1: in.Line[1], X2: in.Line[2], Y2: in.Line[3]}
		if !validGateLine(l) {
			s.writeError(w, http.StatusBadRequest, "INVALID_LINE", "Points must be inside the picture and the line long enough to cross.", nil)
			return
		}
		if err := s.gates.SetGateLine(r.Context(), siteID, cameraID, l); errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Camera not found.", nil)
			return
		} else if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": in.Line})
	case http.MethodDelete:
		if s.requireAdmin(w, r) == nil {
			return
		}
		if err := s.gates.DeleteGateLine(r.Context(), siteID, cameraID); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"line": nil})
	default:
		w.Header().Set("Allow", "GET, PUT, DELETE")
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
	}
}

// handleGateCounts returns in/out totals per camera and per shift for the last N days (site time).
func (s *Server) handleGateCounts(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	days := 7
	if v := r.URL.Query().Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 90 {
			http.Error(w, `{"error":"days must be 1 to 90"}`, http.StatusBadRequest)
			return
		}
		days = n
	}
	if s.gates == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false, "cameras": []interface{}{}, "shifts": []interface{}{}})
		return
	}
	now := time.Now()
	from := now.Add(-time.Duration(days) * 24 * time.Hour)
	bs, tz, err := s.gates.GateBuckets(r.Context(), siteID, from, now.Add(time.Hour))
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	loc, lerr := time.LoadLocation(tz)
	if lerr != nil {
		loc = time.UTC
	}
	type tot struct{ in, out int }
	perCam := map[string]*tot{}
	var order []string
	var cs []zoneshift.Crossing
	for _, b := range bs {
		t := perCam[b.CameraID]
		if t == nil {
			t = &tot{}
			perCam[b.CameraID] = t
			order = append(order, b.CameraID)
		}
		t.in += b.In
		t.out += b.Out
		cs = append(cs, zoneshift.Crossing{Start: b.Start, In: b.In, Out: b.Out})
	}
	cams := make([]map[string]interface{}, 0, len(order))
	for _, id := range order {
		cams = append(cams, map[string]interface{}{"camera_id": id, "in": perCam[id].in, "out": perCam[id].out})
	}
	shifts := []map[string]interface{}{}
	if s.shifts != nil {
		list, err := s.shifts.ListShifts(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		var sh []zoneshift.Shift
		for _, x := range list {
			sh = append(sh, zoneshift.Shift{ID: x.ID, Name: x.Name, StartMin: x.StartMin, EndMin: x.EndMin})
		}
		for i, res := range zoneshift.CountByShift(sh, cs, loc, from, now.Add(time.Hour)) {
			shifts = append(shifts, map[string]interface{}{"shift_id": res.ShiftID, "name": res.ShiftName,
				"start": clock(list[i].StartMin), "end": clock(list[i].EndMin), "in": res.In, "out": res.Out, "net": res.In - res.Out})
		}
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "timezone": tz, "days": days, "cameras": cams, "shifts": shifts})
}

// validBatchID accepts an empty id (older workers) or a short printable token.
func validBatchID(id string) bool {
	if len(id) > 64 {
		return false
	}
	for _, r := range id {
		if r < 33 || r > 126 {
			return false
		}
	}
	return true
}
