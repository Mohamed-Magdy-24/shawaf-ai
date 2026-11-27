package httpapi

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// handleEdgeHeatmap receives foot-point counts from the worker (shared-secret auth).
func (s *Server) handleEdgeHeatmap(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.heatmaps == nil {
		http.Error(w, `{"error":"heatmap unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		SiteID   string `json:"site_id"`
		CameraID string `json:"camera_id"`
		BatchID  string `json:"batch_id"`
		GridW    int    `json:"grid_w"`
		GridH    int    `json:"grid_h"`
		Cells    []struct {
			X    int   `json:"x"`
			Y    int   `json:"y"`
			Hits int64 `json:"hits"`
		} `json:"cells"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(req.SiteID); err != nil || req.CameraID == "" || req.GridW != ports.HeatGridW || req.GridH != ports.HeatGridH ||
		len(req.Cells) == 0 || len(req.Cells) > ports.HeatGridW*ports.HeatGridH {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	cells := make([]ports.HeatCell, 0, len(req.Cells))
	for _, c := range req.Cells {
		if c.X < 0 || c.X >= ports.HeatGridW || c.Y < 0 || c.Y >= ports.HeatGridH || c.Hits < 1 || c.Hits > 1_000_000 {
			http.Error(w, `{"error":"invalid cell"}`, http.StatusBadRequest)
			return
		}
		cells = append(cells, ports.HeatCell{X: c.X, Y: c.Y, Hits: c.Hits})
	}
	err := s.heatmaps.RecordHeat(ports.WithBatchID(r.Context(), req.BatchID), req.SiteID, req.CameraID, time.Now().UTC().Truncate(time.Hour), cells)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"unknown camera"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": len(cells)})
}

// handleCameraHeatmap returns the grid of counts for one camera over the last N days (1 to 90).
func (s *Server) handleCameraHeatmap(w http.ResponseWriter, r *http.Request, siteID, cameraID string) {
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
	if s.heatmaps == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": false, "cells": []interface{}{}})
		return
	}
	now := time.Now()
	cells, err := s.heatmaps.Heatmap(r.Context(), siteID, cameraID, now.Add(-time.Duration(days)*24*time.Hour), now.Add(time.Hour))
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	var total, peak int64
	out := make([]map[string]interface{}, 0, len(cells))
	for _, c := range cells {
		total += c.Hits
		if c.Hits > peak {
			peak = c.Hits
		}
		out = append(out, map[string]interface{}{"x": c.X, "y": c.Y, "hits": c.Hits})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"available": true, "grid_w": ports.HeatGridW, "grid_h": ports.HeatGridH,
		"days": days, "total_hits": total, "peak_hits": peak, "cells": out})
}
