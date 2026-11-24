package httpapi

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
	"io"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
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

	query := `
		SELECT c.camera_id, c.site_id, c.name, c.rtsp_sub_url, c.status, COALESCE(c.fps_target, 0),
		       COALESCE(h.online, false) AS online,
		       COALESCE(h.fps_decoded, 0.0) AS fps_decoded,
		       h.last_heartbeat_at
		FROM cameras c
		LEFT JOIN camera_health h ON c.site_id = h.site_id AND c.camera_id = h.camera_id
		WHERE c.site_id = $1
		ORDER BY c.name
	`
	cameras := []map[string]interface{}{}
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		rows, err := tx.QueryContext(r.Context(), query, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var cid, sid, name, rtsp, status string
			var fpsTarget int
			var online bool
			var fps float64
			var lastHb *time.Time
			if err := rows.Scan(&cid, &sid, &name, &rtsp, &status, &fpsTarget, &online, &fps, &lastHb); err != nil {
				return err
			}
			healthStatus := "DISCONNECTED"
			if online {
				healthStatus = "STREAMING"
			} else if status == "COVERAGE_LOST" {
				healthStatus = "COVERAGE_LOST"
			}
			var fpsOut interface{} // null means "not set"
			if fpsTarget > 0 {
				fpsOut = fpsTarget
			}
			cameras = append(cameras, map[string]interface{}{
				"id":             cid,
				"site_id":        sid,
				"name":           name,
				"fps_target":     fpsOut,
				"is_active":      status == "ACTIVE",
				"health_status":  healthStatus,
				"current_fps":    fps,
				"last_heartbeat": lastHb,
			})
		}
		return rows.Err()
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"cameras": cameras})
}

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
		for _, camera := range cameras {
			data, _ := json.Marshal(camera)
			var row map[string]interface{}
			json.Unmarshal(data, &row)
			row["is_active"] = camera.Status == "ACTIVE"
			row["health_status"] = "DISCONNECTED"
			row["current_fps"] = 0
			if s.db != nil {
				var online bool
				var fps float64
				var heartbeat time.Time
				err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
					return tx.QueryRowContext(r.Context(), `SELECT online,fps_decoded,last_heartbeat_at FROM camera_health WHERE site_id=$1 AND camera_id=$2`, siteID, camera.CameraID).Scan(&online, &fps, &heartbeat)
				})
				if err == nil {
					row["last_heartbeat"] = heartbeat
					row["current_fps"] = fps
					if online && time.Since(heartbeat) < 15*time.Second {
						row["health_status"] = "STREAMING"
					} else {
						row["health_status"] = "STALE"
					}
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

func (s *Server) handleSiteNVRs(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.nvrPort == nil {
		http.Error(w, `{"error":"nvr registry port not configured"}`, http.StatusServiceUnavailable)
		return
	}

	if r.Method == http.MethodGet {
		nvrs, err := s.nvrPort.GetNVRs(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		if nvrs == nil {
			nvrs = []*ports.NVR{}
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"nvrs": nvrs})
		return
	}

	if r.Method == http.MethodPost {
		claims, _ := r.Context().Value("user_claims").(*UserClaims)
		if claims == nil || (claims.Role != "admin" && claims.Role != "operator") {
			s.writeError(w, 403, "FORBIDDEN", "NVR management permission required", nil)
			return
		}
		var req struct {
			NVRID    string `json:"nvr_id"`
			Name     string `json:"name"`
			Vendor   string `json:"vendor"`
			HostIP   string `json:"host_ip"`
			Port     int    `json:"port"`
			Username string `json:"username"`
			Password string `json:"password"`
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
			http.Error(w, `{"error":"invalid nvr payload"}`, http.StatusBadRequest)
			return
		}

		if req.HostIP == "" || req.Name == "" || (req.Vendor != "DAHUA" && req.Vendor != "HIKVISION") {
			s.writeError(w, 400, "INVALID_NVR", "Name, host and supported vendor required", nil)
			return
		}
		if req.Port == 0 {
			req.Port = 554
		}
		if req.Port < 1 || req.Port > 65535 {
			s.writeError(w, 400, "INVALID_PORT", "Port must be between 1 and 65535", nil)
			return
		}
		if len(req.Name) > 120 {
			s.writeError(w, 400, "INVALID_NAME", "NVR name is too long (max 120)", nil)
			return
		}
		// The NVR host later becomes the host of every channel URL, so it must pass the same
		// SSRF policy as a camera target (numeric IP, no loopback/link-local/metadata ranges).
		if net.ParseIP(req.HostIP) == nil ||
			network.ValidateCameraTarget(r.Context(), "rtsp://"+net.JoinHostPort(req.HostIP, strconv.Itoa(req.Port))+"/") != nil {
			s.writeError(w, 400, "INVALID_TARGET", "NVR host must be a permitted numeric IP address", nil)
			return
		}
		if req.NVRID == "" {
			req.NVRID = "nvr_" + uuid.NewString()
		}
		if !validResourceID(req.NVRID) {
			s.writeError(w, 400, "INVALID_NVR_ID", "NVR id may use letters, digits, dot, dash and underscore only (max 64)", nil)
			return
		}
		if req.Name == "" {
			req.Name = req.NVRID
		}

		if s.encryptionKey == "" {
			s.writeError(w, 503, "ENCRYPTION_UNCONFIGURED", "NVR credential storage is not configured", nil)
			return
		}
		encPass, err := crypto.Encrypt(req.Password, s.encryptionKey)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Camera credential could not be protected.", err)
			return
		}

		nvr := &ports.NVR{
			SiteID:            siteID,
			NVRID:             req.NVRID,
			Name:              req.Name,
			Vendor:            req.Vendor,
			HostIP:            req.HostIP,
			Port:              req.Port,
			Username:          req.Username,
			EncryptedPassword: encPass,
			Status:            "ACTIVE",
		}

		if err := s.nvrPort.RegisterNVR(r.Context(), nvr); err != nil {
			s.fail(w, http.StatusInternalServerError, "NVR could not be saved.", err)
			return
		}

		s.writeJSON(w, http.StatusCreated, map[string]interface{}{
			"ok":  true,
			"nvr": map[string]interface{}{"nvr_id": nvr.NVRID, "name": nvr.Name, "vendor": nvr.Vendor, "host_ip": nvr.HostIP, "port": nvr.Port, "status": nvr.Status},
		})
		return
	}

	http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
}

func (s *Server) handleWebRTCSDP(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
		return
	}

	// D-011 Role check: Only security_manager, senior_management, corp_admin, and ADMIN may access live video
	if claims.Role != "admin" && claims.Role != "operator" {
		http.Error(w, `{"error":"forbidden: D-011 role policy denies live video access to factory_operator"}`, http.StatusForbidden)
		return
	}

	var req struct {
		SiteID   string `json:"site_id"`
		CameraID string `json:"camera_id"`
		SDP      string `json:"sdp"`
		Stream   string `json:"stream"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}

	// Verify user has access to this site
	hasSite := false
	for _, sid := range claims.SiteIDs {
		if sid == req.SiteID {
			hasSite = true
			break
		}
	}
	if !hasSite && claims.Role != "admin" {
		http.Error(w, `{"error":"forbidden: user not authorized for requested site"}`, http.StatusForbidden)
		return
	}

	streamProfile := "main"
	if req.Stream != "" {
		streamProfile = req.Stream
	}

	answerSDP, err := s.exchangeAuthorizedVideo(r, claims, req.SiteID, req.CameraID, req.SDP)
	if err != nil {
		http.Error(w, `{"error":"Live video unavailable. Check camera, permissions and connection."}`, http.StatusBadGateway)
		return
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"sdp":    answerSDP,
		"stream": streamProfile,
	})
}

func (s *Server) handleCameraWebRTC(w http.ResponseWriter, r *http.Request, siteID, cameraID string) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
		return
	}

	// D-011 Role check: Only security_manager, senior_management, corp_admin, and ADMIN may access live video
	if claims.Role != "admin" && claims.Role != "operator" {
		http.Error(w, `{"error":"forbidden: D-011 role policy denies live video access to factory_operator"}`, http.StatusForbidden)
		return
	}

	// Authorize operator access to target siteID
	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	var req struct {
		SDP    string `json:"sdp"`
		Stream string `json:"stream"`
	}

	streamProfile := "main"
	var sdpOffer string

	contentType := r.Header.Get("Content-Type")
	if strings.Contains(contentType, "application/json") {
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
			http.Error(w, `{"error":"invalid json payload"}`, http.StatusBadRequest)
			return
		}
		sdpOffer = req.SDP
		if req.Stream != "" {
			streamProfile = req.Stream
		}
	} else {
		bodyBytes, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 1<<20))
		if err != nil {
			http.Error(w, `{"error":"failed to read sdp body"}`, http.StatusBadRequest)
			return
		}
		sdpOffer = string(bodyBytes)
		if qStream := r.URL.Query().Get("stream"); qStream != "" {
			streamProfile = qStream
		}
	}

	if sdpOffer == "" {
		http.Error(w, `{"error":"empty sdp offer"}`, http.StatusBadRequest)
		return
	}

	if s.go2rtcProxy == nil {
		http.Error(w, `{"error":"go2rtc proxy service unavailable"}`, http.StatusServiceUnavailable)
		return
	}

	answerSDP, err := s.exchangeAuthorizedVideo(r, claims, siteID, cameraID, sdpOffer)
	if err != nil {
		http.Error(w, `{"error":"Live video unavailable. Check camera, permissions and connection."}`, http.StatusBadGateway)
		return
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"sdp":    answerSDP,
		"stream": streamProfile,
	})
}

func (s *Server) exchangeAuthorizedVideo(r *http.Request, claims *UserClaims, site, camera, offer string) (string, error) {
	if !negotiateLimiter.allow(claims.UserID + getClientIP(r)) {
		return "", fmt.Errorf("live negotiation rate limited")
	}
	if s.db == nil || s.go2rtcProxy == nil {
		return "", fmt.Errorf("live service unavailable")
	}
	tx, e := s.db.BeginTx(r.Context(), nil)
	if e != nil {
		return "", e
	}
	defer tx.Rollback()
	if _, e = tx.ExecContext(r.Context(), `SELECT set_config('app.site_id',$1,true)`, site); e != nil {
		return "", e
	}
	var raw string
	if e = tx.QueryRowContext(r.Context(), `SELECT rtsp_sub_url FROM cameras WHERE site_id=$1 AND camera_id=$2`, site, camera).Scan(&raw); e != nil {
		return "", e
	}
	if e = tx.Commit(); e != nil {
		return "", e
	}
	raw, e = crypto.DecryptCameraURL(raw)
	if e != nil {
		return "", e
	}
	check := func() bool { return s.liveSessionValid(claims, site) }
	if !check() {
		return "", fmt.Errorf("session unavailable")
	}
	lease, e := rtspguard.NewLease(raw, check, 30*time.Second)
	if e != nil {
		return "", e
	}
	release, e := liveSessions.acquire(claims.UserID, site+"/"+camera)
	if e != nil {
		lease.Release()
		return "", e
	}
	name := "session_" + uuid.NewString()
	lease.OnRelease(func() { release(); s.go2rtcProxy.DeleteStream(name) })
	answer, e := s.go2rtcProxy.ExchangeGuardedSDP(r.Context(), name, lease.URL, offer)
	if e != nil {
		lease.Release()
		s.go2rtcProxy.DeleteStream(name)
		return "", e
	}
	select {
	case <-lease.Done():
		s.go2rtcProxy.DeleteStream(name)
		return "", fmt.Errorf("session ended during negotiation")
	default:
	}
	go func() {
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()

		for {
			select {
			case <-lease.Done():
				return
			case <-ticker.C:
				if !check() || !s.go2rtcProxy.HasConsumers(name) {
					lease.Release()
					return
				}
			}
		}
	}()
	return answer, nil
}

var resourceIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$`)
var nonSlugChars = regexp.MustCompile(`[^a-z0-9]+`)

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
