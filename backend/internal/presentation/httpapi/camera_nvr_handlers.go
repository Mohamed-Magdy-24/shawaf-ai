package httpapi

import (
	"database/sql"
	"encoding/json"
	"net"
	"net/http"
	"strconv"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
)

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

// handleDeleteNVR removes a saved NVR appliance. It is refused (409) while cameras still point at it,
// so a delete never leaves a camera with a dangling recorder. The password is erased with the row.
func (s *Server) handleDeleteNVR(w http.ResponseWriter, r *http.Request, siteID, nvrID string) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || (claims.Role != "admin" && claims.Role != "operator") {
		s.writeError(w, 403, "FORBIDDEN", "NVR management permission required", nil)
		return
	}
	var inUse int
	var deleted int64
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		if err := tx.QueryRow(`SELECT count(*) FROM cameras WHERE site_id=$1 AND nvr_id=$2`, siteID, nvrID).Scan(&inUse); err != nil {
			return err
		}
		if inUse > 0 {
			return nil
		}
		res, err := tx.Exec(`DELETE FROM nvrs WHERE site_id=$1 AND nvr_id=$2`, siteID, nvrID)
		if err != nil {
			return err
		}
		deleted, _ = res.RowsAffected()
		return nil
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The NVR could not be deleted.", err)
		return
	}
	if inUse > 0 {
		s.writeError(w, http.StatusConflict, "NVR_IN_USE", "Cameras still use this NVR. Remove or move them first.", map[string]interface{}{"cameras": inUse})
		return
	}
	if deleted == 0 {
		s.writeError(w, http.StatusNotFound, "NVR_NOT_FOUND", "No such NVR on this site.", nil)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "NVR_DELETED", "nvrs", map[string]interface{}{"nvr_id": nvrID})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"ok": true})
}
