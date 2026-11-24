package httpapi

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"strings"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
)

// handleCameraItem serves PUT (edit) and DELETE (remove) for one camera. Administrators only:
// removing or re-pointing a camera changes what the site is monitoring.
func (s *Server) handleCameraItem(w http.ResponseWriter, r *http.Request, siteID, cameraID string) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "Sign in again.", nil)
		return
	}
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only an administrator can edit or delete cameras.", nil)
		return
	}
	if !validResourceID(cameraID) {
		s.writeError(w, http.StatusBadRequest, "INVALID_CAMERA_ID", "Camera id is not valid.", nil)
		return
	}
	if s.db == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "Camera registry unavailable.", nil)
		return
	}
	switch r.Method {
	case http.MethodDelete:
		s.deleteCamera(w, r, claims, siteID, cameraID)
	case http.MethodPut, http.MethodPatch:
		s.updateCamera(w, r, claims, siteID, cameraID)
	default:
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Use PUT or DELETE.", nil)
	}
}

func (s *Server) deleteCamera(w http.ResponseWriter, r *http.Request, claims *UserClaims, siteID, cameraID string) {
	// Stop analysis first so the worker does not keep reading a camera that no longer exists.
	// Best effort: when the worker is down there is nothing to stop.
	if s.InferenceRunning(siteID, cameraID) {
		_, status := s.workerRequest(r.Context(), "POST", "/cameras/stop", map[string]interface{}{"site_id": siteID, "camera_id": cameraID})
		if status >= 300 {
			s.writeError(w, http.StatusConflict, "INFERENCE_RUNNING", "Stop inference for this camera first (open the camera and press STOP INFERENCE), then delete it.", nil)
			return
		}
	}
	key := siteID + "/" + cameraID
	workerLeases.Lock()
	if l := workerLeases.m[key]; l != nil {
		delete(workerLeases.m, key)
		l.Release()
	}
	workerLeases.Unlock()

	var removed int64
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		// zones and camera_health rows follow through ON DELETE CASCADE. Events, violations and
		// audit history are kept on purpose.
		res, e := tx.ExecContext(r.Context(), `DELETE FROM cameras WHERE site_id=$1 AND camera_id=$2`, siteID, cameraID)
		if e != nil {
			return e
		}
		removed, _ = res.RowsAffected()
		return nil
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Camera could not be deleted.", err)
		return
	}
	if removed == 0 {
		s.writeError(w, http.StatusNotFound, "CAMERA_NOT_FOUND", "Camera does not exist in the selected site.", nil)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "CAMERA_DELETED", cameraID, map[string]interface{}{"camera_id": cameraID, "operator": claims.FullName})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"ok": true, "deleted": cameraID})
}

func (s *Server) updateCamera(w http.ResponseWriter, r *http.Request, claims *UserClaims, siteID, cameraID string) {
	var req struct {
		Name      *string `json:"name"`
		TargetFPS *int    `json:"fps_target"`
		RTSPURL   *string `json:"rtsp_url"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_PAYLOAD", "Invalid camera payload.", nil)
		return
	}
	if req.Name == nil && req.TargetFPS == nil && req.RTSPURL == nil {
		s.writeError(w, http.StatusBadRequest, "NOTHING_TO_CHANGE", "Send a name, an FPS target or a stream URL.", nil)
		return
	}
	var name string
	if req.Name != nil {
		name = strings.TrimSpace(*req.Name)
		if name == "" || len(name) > 120 {
			s.writeError(w, http.StatusBadRequest, "INVALID_NAME", "Camera name is required (max 120 characters).", nil)
			return
		}
	}
	if req.TargetFPS != nil && (*req.TargetFPS < minTargetFPS || *req.TargetFPS > maxTargetFPS) {
		s.writeError(w, http.StatusBadRequest, "INVALID_FPS", "fps_target must be a whole number from 1 to 60", nil)
		return
	}
	var encrypted string
	if req.RTSPURL != nil {
		raw := strings.TrimSpace(*req.RTSPURL)
		if err := validateStreamURLShape(raw); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_STREAM_URL", err.Error(), nil)
			return
		}
		if network.ValidateCameraTarget(r.Context(), raw) != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_TARGET", "Camera target prohibited or unresolved", nil)
			return
		}
		if !ports.ValidateRTSPURL(raw) {
			s.writeError(w, http.StatusBadRequest, "INVALID_STREAM_URL", "The stream URL is not a valid rtsp:// address.", nil)
			return
		}
		if s.InferenceRunning(siteID, cameraID) {
			s.writeError(w, http.StatusConflict, "INFERENCE_RUNNING", "Stop inference for this camera before changing its stream URL.", nil)
			return
		}
		enc, err := crypto.EncryptCameraURL(raw)
		if err != nil {
			s.fail(w, http.StatusServiceUnavailable, "Camera credential cannot be stored.", err)
			return
		}
		encrypted = enc
	}
	var found int64
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		res, e := tx.ExecContext(r.Context(), `UPDATE cameras SET
			name = COALESCE($3, name),
			fps_target = COALESCE($4, fps_target),
			rtsp_sub_url = COALESCE($5, rtsp_sub_url)
			WHERE site_id=$1 AND camera_id=$2`,
			siteID, cameraID, nullableString(req.Name != nil, name), req.TargetFPS, nullableString(req.RTSPURL != nil, encrypted))
		if e != nil {
			return e
		}
		found, _ = res.RowsAffected()
		return nil
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Camera could not be updated.", err)
		return
	}
	if found == 0 {
		s.writeError(w, http.StatusNotFound, "CAMERA_NOT_FOUND", "Camera does not exist in the selected site.", nil)
		return
	}
	changed := []string{}
	if req.Name != nil {
		changed = append(changed, "name")
	}
	if req.TargetFPS != nil {
		changed = append(changed, "fps_target")
	}
	if req.RTSPURL != nil {
		changed = append(changed, "stream_url")
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "CAMERA_UPDATED", cameraID, map[string]interface{}{"camera_id": cameraID, "fields": changed, "operator": claims.FullName})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"ok": true, "camera_id": cameraID, "changed": changed})
}

func nullableString(set bool, v string) interface{} {
	if !set {
		return nil
	}
	return v
}
