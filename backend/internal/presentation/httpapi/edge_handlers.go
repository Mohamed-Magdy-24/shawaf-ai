package httpapi

import (
	"encoding/json"
	"errors"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"net/http"

	"github.com/industrial-ai/surveillance/backend/internal/application"
)

// maxEdgeEventBytes caps one ingest body so a leaked worker token cannot stream unbounded data.
const maxEdgeEventBytes = 1 << 20

func (s *Server) handleEdgeSubmitEvent(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	if s.ingestionSvc == nil {
		http.Error(w, `{"error":"ingestion service unavailable"}`, http.StatusServiceUnavailable)
		return
	}

	var req application.SubmitEventRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxEdgeEventBytes)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}

	event, err := s.ingestionSvc.SubmitEvent(r.Context(), &req)
	if errors.Is(err, application.ErrInvalidEvent) {
		http.Error(w, `{"error":"invalid event"}`, http.StatusBadRequest)
		return
	}
	if errors.Is(err, domain.ErrEventSuppressed) {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"accepted": true, "suppressed": true})
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}

	_ = s.wsHub.BroadcastEvent(event.SiteID, event)
	s.writeJSON(w, http.StatusCreated, event)
}

func (s *Server) handleEdgeHeartbeat(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	var req struct {
		SiteID    string  `json:"site_id"`
		CameraID  string  `json:"camera_id"`
		FPS       float64 `json:"fps"`
		Drops     int64   `json:"drops"`
		LatencyMs float64 `json:"latency_ms"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}

	if s.ingestionSvc != nil {
		err := s.ingestionSvc.RecordHeartbeat(r.Context(), req.SiteID, req.CameraID, req.FPS, req.Drops, req.LatencyMs)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
	}

	s.writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
