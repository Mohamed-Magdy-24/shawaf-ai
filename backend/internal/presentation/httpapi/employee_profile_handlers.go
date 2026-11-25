package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"image"
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/photovault"
)

const (
	maxPhotoBytes   = 5 << 20
	maxPhotosPerEmp = 8
	minPhotoSidePx  = 160
	maxPhotoSidePx  = 8000
	// maxPhotoPixels caps decoded memory (about 4 bytes per pixel): 16 MP covers any phone photo.
	maxPhotoPixels = 16_000_000
	// maxConcurrentPhotoDecodes bounds peak memory to about 2 x 64 MB however many uploads arrive.
	maxConcurrentPhotoDecodes = 2
	photoDecodeWait           = 3 * time.Second
	maxUploadRequest          = 40 << 20
	violationsPerPage         = 100
)

var photoDecodeGate = make(chan struct{}, maxConcurrentPhotoDecodes)

func (s *Server) photoSeal() (*photovault.Vault, error) {
	s.vaultOnce.Do(func() { s.vault, s.vaultErr = photovault.New(s.encryptionKey) })
	return s.vault, s.vaultErr
}

func photoAAD(siteID, employeeID string) []byte { return []byte(siteID + "|" + employeeID) }

func requestClaims(r *http.Request) *UserClaims {
	c, _ := r.Context().Value("user_claims").(*UserClaims)
	return c
}

// requireAdmin guards biometric data. Site operators can see who a person is and what they did,
// never the photos, and cannot add or remove them.
func (s *Server) requireAdmin(w http.ResponseWriter, r *http.Request) *UserClaims {
	c := requestClaims(r)
	if c == nil || c.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "ADMIN_ONLY", "Only an administrator can manage employee photos.", nil)
		return nil
	}
	return c
}

type photoMeta struct {
	ID        string    `json:"id"`
	MimeType  string    `json:"mime_type"`
	ByteSize  int       `json:"byte_size"`
	Width     int       `json:"width"`
	Height    int       `json:"height"`
	CreatedAt time.Time `json:"created_at"`
}

type employeeViolation struct {
	ID         string    `json:"id"`
	Type       string    `json:"type"`
	CameraID   string    `json:"camera_id"`
	CameraName string    `json:"camera_name"`
	Status     string    `json:"status"`
	CreatedAt  time.Time `json:"created_at"`
	HasClip    bool      `json:"has_clip"`
	IncidentID *string   `json:"incident_id"`
}

type auditEntry struct {
	Action string    `json:"action"`
	Actor  string    `json:"actor"`
	Detail string    `json:"detail,omitempty"`
	At     time.Time `json:"at"`
}

// handleEmployeeProfile routes /sites/{site}/employees/{employee}[/photos[/{photo}]].
func (s *Server) handleEmployeeProfile(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	empID := parts[5]
	if !accounts.ValidUsername(empID) {
		s.writeError(w, http.StatusBadRequest, "INVALID_EMPLOYEE_ID", "Employee ID is not valid.", nil)
		return
	}
	if r.Method == http.MethodPost || r.Method == http.MethodDelete {
		// Keep the worker's gallery in step with enrolment changes. It is a no-op while face matching is off.
		defer func() { go s.syncIdentityToWorker(context.Background(), siteID) }()
	}
	switch {
	case len(parts) == 6:
		switch r.Method {
		case http.MethodGet:
			s.getEmployeeProfile(w, r, siteID, empID)
		case http.MethodPut, http.MethodPatch:
			s.updateEmployee(w, r, siteID, empID)
		case http.MethodDelete:
			s.deleteEmployee(w, r, siteID, empID)
		default:
			w.Header().Set("Allow", "GET, PUT, PATCH, DELETE")
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Method not allowed.", nil)
		}
	case len(parts) == 7 && parts[6] == "photos" && r.Method == http.MethodPost:
		s.addEmployeePhotos(w, r, siteID, empID)
	case len(parts) == 8 && parts[6] == "photos" && r.Method == http.MethodGet:
		s.getEmployeePhoto(w, r, siteID, empID, parts[7])
	case len(parts) == 8 && parts[6] == "photos" && r.Method == http.MethodDelete:
		s.deleteEmployeePhoto(w, r, siteID, empID, parts[7])
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "Not found.", nil)
	}
}

func audit(tx *sql.Tx, siteID, empID, action, actor, detail string) error {
	_, err := tx.Exec(`INSERT INTO employee_audit (site_id, employee_id, action, actor, detail) VALUES ($1,$2,$3,$4,$5)`,
		siteID, empID, action, actor, detail)
	return err
}

func (s *Server) getEmployeeProfile(w http.ResponseWriter, r *http.Request, siteID, empID string) {
	c := requestClaims(r)
	if s.employees == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Employee profiles are temporarily unavailable.", nil)
		return
	}
	isAdmin := c != nil && c.Role == "admin"
	rec, err := s.employees.GetEmployeeProfile(r.Context(), siteID, empID, violationsPerPage, isAdmin)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "EMPLOYEE_NOT_FOUND", "No such employee on this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The profile could not be loaded.", err)
		return
	}
	out := map[string]interface{}{}
	out["employee"] = map[string]interface{}{"site_id": siteID, "employee_id": empID, "full_name": rec.FullName,
		"department": rec.Department, "source_type": rec.SourceType, "is_active": rec.IsActive, "created_at": rec.CreatedAt}
	photos := []photoMeta{}
	if isAdmin || c == nil { // operators never receive photo handles
		for _, p := range rec.Photos {
			photos = append(photos, photoMeta{ID: p.ID, MimeType: p.MimeType, ByteSize: p.ByteSize, Width: p.Width, Height: p.Height, CreatedAt: p.CreatedAt})
		}
	}
	out["photos"] = photos
	out["photo_count"] = len(photos)
	viol := []employeeViolation{}
	for _, v := range rec.Violations {
		viol = append(viol, employeeViolation{ID: v.ID, Type: v.Type, CameraID: v.CameraID, CameraName: v.CameraName,
			Status: v.Status, CreatedAt: v.CreatedAt, HasClip: v.HasClip, IncidentID: v.IncidentID})
	}
	out["violations"] = viol
	if isAdmin {
		log := []auditEntry{}
		for _, a := range rec.Audit {
			log = append(log, auditEntry{Action: a.Action, Actor: a.Actor, Detail: a.Detail, At: a.At})
		}
		out["audit"] = log
	}
	w.Header().Set("Cache-Control", "no-store")
	s.writeJSON(w, http.StatusOK, out)
}

func (s *Server) addEmployeePhotos(w http.ResponseWriter, r *http.Request, siteID, empID string) {
	c := s.requireAdmin(w, r)
	if c == nil {
		return
	}
	v, err := s.photoSeal()
	if err != nil {
		s.fail(w, http.StatusServiceUnavailable, "Photo storage is not configured.", err)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadRequest)
	if err := r.ParseMultipartForm(8 << 20); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_UPLOAD", "The upload could not be read.", nil)
		return
	}
	files := r.MultipartForm.File["photos"]
	if len(files) == 0 {
		files = r.MultipartForm.File["photo"]
	}
	if len(files) == 0 {
		s.writeError(w, http.StatusBadRequest, "NO_PHOTOS", "Attach at least one photo.", nil)
		return
	}

	type verdict struct {
		Name   string `json:"name"`
		OK     bool   `json:"ok"`
		Reason string `json:"reason,omitempty"`
		ID     string `json:"id,omitempty"`
		Width  int    `json:"width,omitempty"`
		Height int    `json:"height,omitempty"`
	}
	if s.employees == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Photo storage is temporarily unavailable.", nil)
		return
	}
	// Validate, hash and seal every file first; the store applies limits and duplicates under a row lock.
	items := make([]ports.PhotoItem, 0, len(files))
	for _, fh := range files {
		it := ports.PhotoItem{Name: fh.Filename}
		raw, reason := readPhoto(fh)
		if reason != "" {
			it.PreReason = reason
			items = append(items, it)
			continue
		}
		cfg, format, _ := image.DecodeConfig(bytes.NewReader(raw))
		sum := sha256.Sum256(raw)
		sealed, sErr := v.Seal(raw, photoAAD(siteID, empID))
		if sErr != nil {
			s.fail(w, http.StatusInternalServerError, "The photos could not be stored.", sErr)
			return
		}
		it.ID, it.Mime, it.Hash, it.Sealed, it.ByteSize = uuid.NewString(), "image/"+format, hex.EncodeToString(sum[:]), sealed, len(raw)
		it.Width, it.Height = cfg.Width, cfg.Height
		items = append(items, it)
	}
	outcomes, err := s.employees.AddEmployeePhotos(r.Context(), siteID, empID, c.UserID, maxPhotosPerEmp, items)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "EMPLOYEE_NOT_FOUND", "No such employee on this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The photos could not be stored.", err)
		return
	}
	results := make([]verdict, 0, len(outcomes))
	added := 0
	for i, o := range outcomes {
		res := verdict{Name: o.Name, OK: o.OK, Reason: o.Reason, ID: o.ID}
		if o.OK || o.Reason == "this photo is already enrolled" {
			res.Width, res.Height = items[i].Width, items[i].Height
		}
		if o.OK {
			added++
		}
		results = append(results, res)
	}
	status := http.StatusCreated
	if added == 0 {
		status = http.StatusUnprocessableEntity
	}
	s.writeJSON(w, status, map[string]interface{}{"added": added, "results": results})
}

// validEmployeeEdit reports whether the edited name and department may be saved.
func validEmployeeEdit(fullName, department string) bool {
	fullName = strings.TrimSpace(fullName)
	return fullName != "" && len(fullName) <= maxEmployeeNameLen && len(department) <= maxEmployeeDepartmentLen
}

// updateEmployee changes the name and department of one employee. Admin only; the change is audited
// by field name (never the values), and the worker gallery is refreshed because labels come from it.
func (s *Server) updateEmployee(w http.ResponseWriter, r *http.Request, siteID, empID string) {
	c := s.requireAdmin(w, r)
	if c == nil {
		return
	}
	var req struct {
		FullName   string `json:"full_name"`
		Department string `json:"department"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxEmployeeEditBodyBytes)).Decode(&req); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_BODY", "Send full_name and department as JSON.", nil)
		return
	}
	req.FullName = strings.TrimSpace(req.FullName)
	req.Department = strings.TrimSpace(req.Department)
	if !validEmployeeEdit(req.FullName, req.Department) {
		s.writeError(w, http.StatusBadRequest, "INVALID_EMPLOYEE", "Name is required (up to 128 characters); department up to 128.", nil)
		return
	}
	if s.employees == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Employees are temporarily unavailable.", nil)
		return
	}
	err := s.employees.UpdateEmployee(r.Context(), siteID, empID, req.FullName, req.Department, c.UserID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "EMPLOYEE_NOT_FOUND", "No such employee on this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The employee could not be updated.", err)
		return
	}
	InvalidatePresenceCache(siteID)
	go s.syncIdentityToWorker(context.Background(), siteID)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"ok": true, "employee_id": empID, "full_name": req.FullName, "department": req.Department})
}

func (s *Server) deleteEmployee(w http.ResponseWriter, r *http.Request, siteID, empID string) {
	c := s.requireAdmin(w, r)
	if c == nil {
		return
	}
	if s.employees == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Employees are temporarily unavailable.", nil)
		return
	}
	err := s.employees.DeleteEmployee(r.Context(), siteID, empID, c.UserID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "EMPLOYEE_NOT_FOUND", "No such employee on this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The employee could not be deleted.", err)
		return
	}
	InvalidatePresenceCache(siteID)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"ok": true})
}

// sealFirstPhoto stores a photo sent together with a new employee, the same way the photos endpoint does.
func (s *Server) sealFirstPhoto(r *http.Request, siteID, empID string, raw []byte, actor string) error {
	v, err := s.photoSeal()
	if err != nil {
		return err
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(raw))
	if err != nil {
		return err
	}
	sealed, err := v.Seal(raw, photoAAD(siteID, empID))
	if err != nil {
		return err
	}
	if s.employees == nil {
		return errors.New("employee store unavailable")
	}
	sum := sha256.Sum256(raw)
	return s.employees.AddFirstEmployeePhoto(r.Context(), siteID, empID, actor, ports.PhotoItem{
		ID: uuid.NewString(), Mime: "image/" + format, Hash: hex.EncodeToString(sum[:]), Sealed: sealed,
		ByteSize: len(raw), Width: cfg.Width, Height: cfg.Height})
}

// attachPhotoHandles adds the photo count to every employee, and the first photo id for administrators.
// A failure here only hides avatars; the directory itself still loads.
func (s *Server) attachPhotoHandles(r *http.Request, siteID string, list []*ports.Employee) {
	if len(list) == 0 {
		return
	}
	admin := false
	if c := requestClaims(r); c != nil {
		admin = c.Role == "admin"
	}
	found := map[string]ports.EmployeePhotoCount{}
	if s.employees != nil {
		found, _ = s.employees.PhotoCounts(r.Context(), siteID)
	}
	for _, e := range list {
		if i, ok := found[e.EmployeeID]; ok {
			e.PhotoCount = i.Count
			if admin {
				e.PrimaryPhotoID = i.FirstID
			}
		}
	}
}
