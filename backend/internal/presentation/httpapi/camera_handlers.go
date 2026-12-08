package httpapi

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
)

func (s *Server) handleCameras(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID == "" {
		http.Error(w, `{"error":"site_id parameter required"}`, http.StatusBadRequest)
		return
	}

	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	cameras := []map[string]interface{}{}
	var rowsOut []ports.CameraHealthRow
	var err error
	if s.cameraAdmin != nil {
		rowsOut, err = s.cameraAdmin.ListCameraHealth(r.Context(), siteID)
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	for _, c := range rowsOut {
		healthStatus := "DISCONNECTED"
		if c.Online {
			healthStatus = "STREAMING"
		} else if c.Status == "COVERAGE_LOST" {
			healthStatus = "COVERAGE_LOST"
		}
		var fpsOut interface{} // null means "not set"
		if c.FPSTarget > 0 {
			fpsOut = c.FPSTarget
		}
		cameras = append(cameras, map[string]interface{}{
			"id":             c.CameraID,
			"site_id":        c.SiteID,
			"name":           c.Name,
			"fps_target":     fpsOut,
			"is_active":      c.Status == "ACTIVE",
			"health_status":  healthStatus,
			"current_fps":    c.FPSDecoded,
			"last_heartbeat": c.LastHeartbeat,
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"cameras": cameras})
}

// A camera counts as streaming only if its worker reported within this window.
const heartbeatFreshness = 15 * time.Second

func (s *Server) handleGetSiteCameras(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.cameraPort != nil {
		cameras, err := s.cameraPort.GetCameras(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		if cameras == nil {
			cameras = []*ports.Camera{}
		}
		// Inventory ACTIVE is not measured stream health. Include stored worker
		// heartbeat separately so the player is not permanently DISCONNECTED.
		enriched := make([]map[string]interface{}, 0, len(cameras))
		// One query for every camera's heartbeat (not one per camera).
		beats := map[string]ports.CameraHealthRow{}
		if s.cameraAdmin != nil {
			if rows, err := s.cameraAdmin.ListCameraHealth(r.Context(), siteID); err == nil {
				for _, h := range rows {
					beats[h.CameraID] = h
				}
			}
		}
		for _, camera := range cameras {
			data, _ := json.Marshal(camera)
			var row map[string]interface{}
			json.Unmarshal(data, &row)
			row["is_active"] = camera.Status == "ACTIVE"
			row["health_status"] = "DISCONNECTED"
			row["current_fps"] = 0
			if beat, ok := beats[camera.CameraID]; ok && beat.LastHeartbeat != nil {
				row["last_heartbeat"] = *beat.LastHeartbeat
				row["current_fps"] = beat.FPSDecoded
				if beat.Online && time.Since(*beat.LastHeartbeat) < heartbeatFreshness {
					row["health_status"] = "STREAMING"
				} else {
					row["health_status"] = "STALE"
				}
			}
			enriched = append(enriched, row)
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"cameras": enriched})
		return
	}
	q := r.URL.Query()
	q.Set("site_id", siteID)
	r.URL.RawQuery = q.Encode()
	s.handleCameras(w, r)
}

func (s *Server) handleRegisterSiteCamera(w http.ResponseWriter, r *http.Request, siteID string) {
	claimsVal := r.Context().Value("user_claims")
	if claimsVal == nil {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
		return
	}
	claims := claimsVal.(*UserClaims)

	// RBAC check: only security_manager and senior_management (or admin)
	if claims.Role != "admin" && claims.Role != "operator" {
		http.Error(w, `{"error":"forbidden: insufficient role to register cameras"}`, http.StatusForbidden)
		return
	}

	// Site tenant boundary check
	if claims.Role != "admin" {
		allowed := false
		for _, sID := range claims.SiteIDs {
			if sID == siteID {
				allowed = true
				break
			}
		}
		if !allowed {
			http.Error(w, `{"error":"forbidden: cross-site camera registration prohibited"}`, http.StatusForbidden)
			return
		}
	}

	var req struct {
		CameraID   string   `json:"camera_id"`
		ID         string   `json:"id"`
		NVRID      string   `json:"nvr_id"`
		Name       string   `json:"name"`
		Vendor     string   `json:"vendor"`
		HostIP     string   `json:"host_ip"`
		Port       int      `json:"port"`
		Channel    int      `json:"channel"`
		Username   string   `json:"username"`
		Password   string   `json:"password"`
		CustomPath string   `json:"custom_path"`
		RTSPURL    string   `json:"rtsp_url"`
		RTSPSub    string   `json:"rtsp_sub_url"`
		ONVIFHost  string   `json:"onvif_host"`
		TargetFPS  int      `json:"fps_target"`
		Zones      []string `json:"zones"`
	}

	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid camera payload"}`, http.StatusBadRequest)
		return
	}

	camID := req.CameraID
	if camID == "" {
		camID = req.ID
	}
	if camID == "" && req.Name != "" {
		// Generated ids carry a random suffix: registration upserts by (site, id), so an id
		// derived from the name alone would silently overwrite a second camera with the same name.
		camID = generatedCameraID(req.Name)
	}
	if camID != "" && !validResourceID(camID) {
		s.writeError(w, 400, "INVALID_CAMERA_ID", "Camera id may use letters, digits, dot, dash and underscore only (max 64)", nil)
		return
	}
	if len(req.Name) > 120 {
		s.writeError(w, 400, "INVALID_NAME", "Camera name is too long (max 120)", nil)
		return
	}

	if !validCustomPath(req.CustomPath) {
		s.writeError(w, 400, "INVALID_PATH", "The stream path must not contain spaces or control characters.", nil)
		return
	}

	rtspURL := req.RTSPURL
	if rtspURL == "" {
		rtspURL = req.RTSPSub
	}
	if rtspURL == "" && req.HostIP != "" {
		rtspURL = ports.BuildVendorRTSPURL(req.Vendor, req.HostIP, req.Port, req.Channel, req.Username, req.Password, req.CustomPath)
	}

	if camID == "" || req.Name == "" {
		http.Error(w, `{"error":"camera name is required"}`, http.StatusBadRequest)
		return
	}

	if req.TargetFPS < minTargetFPS || req.TargetFPS > maxTargetFPS {
		s.writeError(w, 400, "INVALID_FPS", "fps_target is required: a whole number from 1 to 60", nil)
		return
	}
	if err := validateStreamURLShape(rtspURL); err != nil {
		s.writeError(w, 400, "INVALID_STREAM_URL", err.Error(), nil)
		return
	}
	if network.ValidateCameraTarget(r.Context(), rtspURL) != nil {
		s.writeError(w, 400, "INVALID_TARGET", "Camera target prohibited or unresolved", nil)
		return
	}
	if !ports.ValidateRTSPURL(rtspURL) {
		s.fail(w, http.StatusBadRequest, "The request could not be completed.", ports.ErrInvalidRTSPURL)
		return
	}

	cam := &ports.Camera{
		SiteID:    siteID,
		CameraID:  camID,
		NVRID:     req.NVRID,
		Name:      req.Name,
		RTSPURL:   rtspURL,
		ONVIFHost: req.ONVIFHost,
		TargetFPS: req.TargetFPS,
		Zones:     req.Zones,
		Status:    "ACTIVE",
	}

	if s.cameraPort == nil {
		s.writeError(w, 503, "REGISTRY_UNAVAILABLE", "camera was not saved: registry unavailable", nil)
		return
	}
	if s.cameraPort != nil {
		if err := s.cameraPort.RegisterCamera(r.Context(), cam); err != nil {
			s.writeError(w, 500, "SAVE_FAILED", "Camera database write failed", nil)
			return
		}
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "CAMERA_CREATED", camID, map[string]interface{}{"camera_id": camID, "operator": claims.FullName})

	liveStatus := "on_demand"
	inference := map[string]interface{}{"status": "not_started", "note": "Saved as inventory only. Start inference explicitly for this camera."}

	sanitized := *cam
	sanitized.RTSPURL = ""
	s.writeJSON(w, http.StatusCreated, map[string]interface{}{
		"ok": true, "camera": sanitized, "live_stream_status": liveStatus, "inference": inference,
	})
}

const (
	minTargetFPS = 1
	maxTargetFPS = 60
	probeTimeout = 6 * time.Second
)

// validateStreamURLShape requires an rtsp URL with an explicit numeric port in 1-65535 (when a
// port is written) and a non-empty stream path. Nothing is filled in on the user's behalf.
func validateStreamURLShape(raw string) error {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" {
		return errors.New("The camera address is not valid")
	}
	if p := u.Port(); p != "" {
		n, convErr := strconv.Atoi(p)
		if convErr != nil || n < 1 || n > 65535 {
			return errors.New("Port must be a number from 1 to 65535")
		}
	}
	if strings.Trim(u.Path, "/") == "" && u.RawQuery == "" {
		return errors.New("The RTSP stream path is required")
	}
	return nil
}

var probeLimiter = NewRateLimiter(1, 2)
var cameraProbeSlots = make(chan struct{}, 2)

func (s *Server) handleCameraTestConnection(w http.ResponseWriter, r *http.Request, siteID string) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	// Probing opens network connections from the server, so only administrators may do it.
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, 403, "FORBIDDEN", "Camera probe requires an administrator", nil)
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
	r.Body = http.MaxBytesReader(w, r.Body, 32768)
	var req struct {
		RTSPURL    string `json:"rtsp_url"`
		Vendor     string `json:"vendor"`
		HostIP     string `json:"host_ip"`
		Port       int    `json:"port"`
		Channel    int    `json:"channel"`
		Username   string `json:"username"`
		Password   string `json:"password"`
		CustomPath string `json:"custom_path"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid test payload"}`, http.StatusBadRequest)
		return
	}

	if !validCustomPath(req.CustomPath) {
		s.writeError(w, 400, "INVALID_PATH", "The stream path must not contain spaces or control characters.", nil)
		return
	}

	targetURL := req.RTSPURL
	if targetURL == "" && req.HostIP != "" {
		targetURL = ports.BuildVendorRTSPURL(req.Vendor, req.HostIP, req.Port, req.Channel, req.Username, req.Password, req.CustomPath)
	}

	if req.Port < 0 || req.Port > 65535 {
		s.writeError(w, 400, "INVALID_PORT", "Port must be between 1 and 65535", nil)
		return
	}
	if targetURL == "" || !ports.ValidateRTSPURL(targetURL) {
		http.Error(w, `{"error":"invalid or missing rtsp url"}`, http.StatusBadRequest)
		return
	}
	if err := validateStreamURLShape(targetURL); err != nil {
		s.writeError(w, 400, "INVALID_STREAM_URL", err.Error(), nil)
		return
	}

	probeRes := network.TestRTSPConnection(r.Context(), targetURL, probeTimeout)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data":          probeRes.Data,
		"reachable":     probeRes.Reachable,
		"sanitized_url": probeRes.SanitizedURL,
		"latency_ms":    probeRes.LatencyMs,
		"rtsp_status":   probeRes.RTSPStatus,
		"error":         probeRes.Error,
	})
}

func (s *Server) handleSiteActiveStreams(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.cameraPort == nil {
		http.Error(w, `{"error":"camera registry port not configured"}`, http.StatusServiceUnavailable)
		return
	}
	cameras, err := s.cameraPort.GetCameras(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	type ActiveStream struct {
		CameraID  string   `json:"camera_id"`
		Name      string   `json:"name"`
		StreamURL string   `json:"stream_url"`
		FPSTarget int      `json:"fps_target"`
		Zones     []string `json:"zones"`
		Status    string   `json:"status"`
	}
	var streams []ActiveStream
	for _, c := range cameras {
		if c.Status == "ACTIVE" {
			streams = append(streams, ActiveStream{
				CameraID:  c.CameraID,
				Name:      c.Name,
				StreamURL: ports.SanitizeRTSPURL(c.RTSPURL),
				FPSTarget: c.TargetFPS,
				Zones:     c.Zones,
				Status:    c.Status,
			})
		}
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id": siteID,
		"streams": streams,
	})
}

func validResourceID(id string) bool { return resourceIDPattern.MatchString(id) }

// generatedCameraID builds a readable, unique, URL-safe id from a camera name.
func generatedCameraID(name string) string {
	slug := strings.Trim(nonSlugChars.ReplaceAllString(strings.ToLower(name), "_"), "_")
	if slug == "" {
		slug = "camera"
	}
	if len(slug) > 40 {
		slug = strings.Trim(slug[:40], "_")
	}
	return "cam_" + slug + "_" + uuid.NewString()[:8]
}

// validCustomPath rejects stream paths that carry whitespace or control characters. Such a path is
// never valid in an RTSP URL and could smuggle extra tokens to a downstream media tool.
func validCustomPath(p string) bool {
	for _, r := range p {
		if r <= 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) {
			return false
		}
	}
	return true
}
