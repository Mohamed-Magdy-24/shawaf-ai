package httpapi

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
)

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

	answerSDP, err := s.exchangeAuthorizedVideo(r, claims, req.SiteID, req.CameraID, req.SDP, streamProfile)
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

	answerSDP, err := s.exchangeAuthorizedVideo(r, claims, siteID, cameraID, sdpOffer, streamProfile)
	if err != nil {
		http.Error(w, `{"error":"Live video unavailable. Check camera, permissions and connection."}`, http.StatusBadGateway)
		return
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"sdp":    answerSDP,
		"stream": streamProfile,
	})
}

func (s *Server) exchangeAuthorizedVideo(r *http.Request, claims *UserClaims, site, camera, offer, profile string) (string, error) {
	if !negotiateLimiter.allow(claims.UserID + getClientIP(r)) {
		return "", fmt.Errorf("live negotiation rate limited")
	}
	if s.cameraAdmin == nil || s.go2rtcProxy == nil {
		return "", fmt.Errorf("live service unavailable")
	}
	raw, e := s.cameraAdmin.CameraStreamURL(r.Context(), site, camera)
	if e != nil {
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
	// The requested profile decides which stream opens: the lighter sub stream starts much sooner.
	// If the camera has no such stream, the saved URL is tried next so the picture still appears.
	if variant := ports.LiveStreamVariant(raw, profile); variant != raw {
		if answer, err := s.openLiveSession(r, claims, site, camera, variant, offer, check); err == nil {
			return answer, nil
		}
	}
	return s.openLiveSession(r, claims, site, camera, raw, offer, check)
}

// openLiveSession starts one revocable relay session for the given stream URL and returns the SDP answer.
func (s *Server) openLiveSession(r *http.Request, claims *UserClaims, site, camera, raw, offer string, check func() bool) (string, error) {
	lease, e := rtspguard.NewLease(raw, check, 30*time.Second)
	if e != nil {
		return "", e
	}
	liveSessions.replaceOldest(claims.UserID, site+"/"+camera)
	release, e := liveSessions.acquire(claims.UserID, site+"/"+camera)
	if e != nil {
		lease.Release()
		return "", e
	}
	name := "session_" + uuid.NewString()
	forget := liveSessions.track(claims.UserID, site+"/"+camera, lease.Release)
	lease.OnRelease(func() { forget(); release(); s.go2rtcProxy.DeleteStream(name) })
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
