package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/onvif"
)

const (
	onvifTimeout     = 6 * time.Second
	defaultONVIFPort = 80
)

// discoverONVIF is the camera lookup. It is a variable only so tests can answer without a camera.
var discoverONVIF = func(ctx context.Context, host string, port int, user, pass string) (*onvif.Result, error) {
	return onvif.NewClient(host, port, user, pass, onvifTimeout).Discover(ctx)
}

// brandOf maps what a camera calls its maker to the brand names the add-camera form offers.
func brandOf(manufacturer string) string {
	m := strings.ToUpper(manufacturer)
	switch {
	case strings.Contains(m, "HIKVISION") || strings.Contains(m, "HIKVISON"):
		return "HIKVISION"
	case strings.Contains(m, "DAHUA"):
		return "DAHUA"
	}
	return ""
}

// handleCameraONVIFDiscover asks a camera or NVR which streams it offers, so the operator picks one
// instead of typing a path. Like the connection test it opens a connection from the server, so it is
// for administrators only, rate limited, and limited to the same camera targets.
func (s *Server) handleCameraONVIFDiscover(w http.ResponseWriter, r *http.Request, siteID string) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, 403, "FORBIDDEN", "Camera discovery requires an administrator", nil)
		return
	}
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if !probeLimiter.allow(claims.UserID + getClientIP(r)) {
		s.writeError(w, 429, "PROBE_RATE", "Wait before another camera probe", nil)
		return
	}
	select {
	case cameraProbeSlots <- struct{}{}:
		defer func() { <-cameraProbeSlots }()
	default:
		s.writeError(w, 429, "PROBE_BUSY", "Two camera probes are already running; try again", nil)
		return
	}
	var req struct {
		HostIP   string `json:"host_ip"`
		Port     int    `json:"port"`
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32768)).Decode(&req); err != nil {
		s.writeError(w, 400, "INVALID_BODY", "Invalid discovery request", nil)
		return
	}
	if req.Port == 0 {
		req.Port = defaultONVIFPort
	}
	if net.ParseIP(req.HostIP) == nil || req.Port < 1 || req.Port > 65535 ||
		network.ValidateCameraTarget(r.Context(), "rtsp://"+net.JoinHostPort(req.HostIP, strconv.Itoa(req.Port))+"/") != nil {
		s.writeError(w, 400, "INVALID_TARGET", "The camera address must be a permitted numeric IP and port", nil)
		return
	}
	if len(req.Username) > 128 || len(req.Password) > 256 {
		s.writeError(w, 400, "INVALID_BODY", "Invalid discovery request", nil)
		return
	}
	res, err := discoverONVIF(r.Context(), req.HostIP, req.Port, req.Username, req.Password)
	switch {
	case errors.Is(err, onvif.ErrAuth):
		s.writeError(w, 422, "CAMERA_AUTH_FAILED", "The camera refused the user name or password", nil)
		return
	case err != nil:
		// The camera's own words are not returned: they can carry internal detail.
		s.writeError(w, 502, "ONVIF_UNAVAILABLE", "The camera did not answer ONVIF on that address and port", nil)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"device": res.Device, "brand": brandOf(res.Device.Manufacturer), "streams": res.Streams,
	})
}
