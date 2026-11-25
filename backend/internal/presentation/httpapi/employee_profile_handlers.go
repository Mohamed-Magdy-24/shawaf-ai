package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"mime/multipart"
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
	out := map[string]interface{}{}
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		var fullName, dept, source string
		var active bool
		var created time.Time
		if err := tx.QueryRow(`SELECT full_name, department, source_type, is_active, created_at FROM employees WHERE site_id=$1 AND employee_id=$2`,
			siteID, empID).Scan(&fullName, &dept, &source, &active, &created); err != nil {
			return err
		}
		out["employee"] = map[string]interface{}{"site_id": siteID, "employee_id": empID, "full_name": fullName,
			"department": dept, "source_type": source, "is_active": active, "created_at": created}

		photos := []photoMeta{}
		rows, err := tx.Query(`SELECT id, mime_type, byte_size, COALESCE((quality->>'width')::int,0), COALESCE((quality->>'height')::int,0), created_at
			FROM employee_photos WHERE site_id=$1 AND employee_id=$2 ORDER BY created_at`, siteID, empID)
		if err != nil {
			return err
		}
		for rows.Next() {
			var p photoMeta
			if err := rows.Scan(&p.ID, &p.MimeType, &p.ByteSize, &p.Width, &p.Height, &p.CreatedAt); err != nil {
				rows.Close()
				return err
			}
			photos = append(photos, p)
		}
		rows.Close()
		if c != nil && c.Role != "admin" {
			photos = []photoMeta{} // operators never receive photo handles
		}
		out["photos"] = photos
		out["photo_count"] = len(photos)

		viol := []employeeViolation{}
		vr, err := tx.Query(`SELECT v.id, v.type, v.camera_id, COALESCE(c.name, v.camera_id), v.status, v.created_at, v.snapshot_path <> '', v.incident_id::text
			FROM violations v LEFT JOIN cameras c ON c.site_id=v.site_id AND c.camera_id=v.camera_id
			WHERE v.site_id=$1 AND v.person_id=$2 ORDER BY v.created_at DESC LIMIT $3`, siteID, empID, violationsPerPage)
		if err != nil {
			return err
		}
		for vr.Next() {
			var v employeeViolation
			if err := vr.Scan(&v.ID, &v.Type, &v.CameraID, &v.CameraName, &v.Status, &v.CreatedAt, &v.HasClip, &v.IncidentID); err != nil {
				vr.Close()
				return err
			}
			viol = append(viol, v)
		}
		vr.Close()
		out["violations"] = viol

		if c != nil && c.Role == "admin" {
			log := []auditEntry{}
			ar, err := tx.Query(`SELECT action, actor, detail, at FROM employee_audit WHERE site_id=$1 AND employee_id=$2 ORDER BY at DESC LIMIT 50`, siteID, empID)
			if err != nil {
				return err
			}
			for ar.Next() {
				var a auditEntry
				if err := ar.Scan(&a.Action, &a.Actor, &a.Detail, &a.At); err != nil {
					ar.Close()
					return err
				}
				log = append(log, a)
			}
			ar.Close()
			out["audit"] = log
		}
		return nil
	})
	if errors.Is(err, sql.ErrNoRows) {
		s.writeError(w, http.StatusNotFound, "EMPLOYEE_NOT_FOUND", "No such employee on this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The profile could not be loaded.", err)
		return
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
	results := make([]verdict, 0, len(files))
	added := 0
	err = s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		var exists bool
		// FOR UPDATE serialises parallel uploads for one employee so the 8-photo limit and the duplicate check cannot be raced.
		if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM employees WHERE site_id=$1 AND employee_id=$2 FOR UPDATE)`, siteID, empID).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			return sql.ErrNoRows
		}
		var count int
		if err := tx.QueryRow(`SELECT count(*) FROM employee_photos WHERE site_id=$1 AND employee_id=$2`, siteID, empID).Scan(&count); err != nil {
			return err
		}
		for _, fh := range files {
			res := verdict{Name: fh.Filename}
			if count+added >= maxPhotosPerEmp {
				res.Reason = "limit of 8 photos per employee reached"
				results = append(results, res)
				continue
			}
			raw, reason := readPhoto(fh)
			if reason != "" {
				res.Reason = reason
				results = append(results, res)
				continue
			}
			cfg, format, _ := image.DecodeConfig(bytes.NewReader(raw))
			res.Width, res.Height = cfg.Width, cfg.Height
			sum := sha256.Sum256(raw)
			hash := hex.EncodeToString(sum[:])
			var dup bool
			if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM employee_photos WHERE site_id=$1 AND employee_id=$2 AND sha256=$3)`, siteID, empID, hash).Scan(&dup); err != nil {
				return err
			}
			if dup {
				res.Reason = "this photo is already enrolled"
				results = append(results, res)
				continue
			}
			sealed, err := v.Seal(raw, photoAAD(siteID, empID))
			if err != nil {
				return err
			}
			id := uuid.NewString()
			mime := "image/" + format
			quality := fmt.Sprintf(`{"width":%d,"height":%d}`, cfg.Width, cfg.Height)
			if _, err := tx.Exec(`INSERT INTO employee_photos (id, site_id, employee_id, sealed, mime_type, sha256, byte_size, quality, created_by)
				VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb,$9)`, id, siteID, empID, sealed, mime, hash, len(raw), quality, c.UserID); err != nil {
				return err
			}
			if err := audit(tx, siteID, empID, "PHOTO_ADDED", c.UserID, id); err != nil {
				return err
			}
			res.OK, res.ID = true, id
			added++
			results = append(results, res)
		}
		return nil
	})
	if errors.Is(err, sql.ErrNoRows) {
		s.writeError(w, http.StatusNotFound, "EMPLOYEE_NOT_FOUND", "No such employee on this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The photos could not be stored.", err)
		return
	}
	status := http.StatusCreated
	if added == 0 {
		status = http.StatusUnprocessableEntity
	}
	s.writeJSON(w, status, map[string]interface{}{"added": added, "results": results})
}

// readPhoto validates one upload. The reason is shown to the user as-is, so it states what to fix.
func readPhoto(fh *multipart.FileHeader) ([]byte, string) {
	if fh.Size > maxPhotoBytes {
		return nil, "larger than 5 MB"
	}
	f, err := fh.Open()
	if err != nil {
		return nil, "could not be read"
	}
	defer f.Close()
	raw, err := io.ReadAll(io.LimitReader(f, maxPhotoBytes+1))
	if err != nil || len(raw) > maxPhotoBytes {
		return nil, "larger than 5 MB"
	}
	return sanitizePhoto(raw)
}

// sanitizePhoto checks the bytes are a real, fully decodable JPEG or PNG of a sane size, then
// re-encodes the pixels. Re-encoding drops everything that is not image data: trailing payloads
// (polyglot files), embedded scripts or archives, and EXIF metadata such as GPS position.
func sanitizePhoto(raw []byte) ([]byte, string) {
	ct := http.DetectContentType(raw)
	if ct != "image/jpeg" && ct != "image/png" {
		return nil, "not a JPEG or PNG image"
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(raw))
	if err != nil {
		return nil, "the image file is damaged"
	}
	if cfg.Width < minPhotoSidePx || cfg.Height < minPhotoSidePx {
		return nil, fmt.Sprintf("too small (%dx%d); at least %dx%d pixels are needed for a usable face", cfg.Width, cfg.Height, minPhotoSidePx, minPhotoSidePx)
	}
	if cfg.Width > maxPhotoSidePx || cfg.Height > maxPhotoSidePx || cfg.Width*cfg.Height > maxPhotoPixels {
		return nil, "dimensions are too large (16 megapixels at most)"
	}
	select {
	case photoDecodeGate <- struct{}{}:
		defer func() { <-photoDecodeGate }()
	case <-time.After(photoDecodeWait):
		return nil, "the server is busy processing other photos; try this one again in a moment"
	}
	img, _, err := image.Decode(bytes.NewReader(raw))
	if err != nil {
		return nil, "the image file is damaged"
	}
	var out bytes.Buffer
	if ct == "image/png" {
		err = png.Encode(&out, img)
	} else {
		err = jpeg.Encode(&out, img, &jpeg.Options{Quality: 95})
	}
	if err != nil {
		return nil, "the image could not be processed"
	}
	return out.Bytes(), ""
}

func (s *Server) getEmployeePhoto(w http.ResponseWriter, r *http.Request, siteID, empID, photoID string) {
	c := s.requireAdmin(w, r)
	if c == nil {
		return
	}
	if _, err := uuid.Parse(photoID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_PHOTO_ID", "Photo ID is not valid.", nil)
		return
	}
	v, err := s.photoSeal()
	if err != nil {
		s.fail(w, http.StatusServiceUnavailable, "Photo storage is not configured.", err)
		return
	}
	var plain []byte
	var mime string
	err = s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		var sealed []byte
		if err := tx.QueryRow(`SELECT sealed, mime_type FROM employee_photos WHERE id=$1 AND site_id=$2 AND employee_id=$3`,
			photoID, siteID, empID).Scan(&sealed, &mime); err != nil {
			return err
		}
		p, err := v.Open(sealed, photoAAD(siteID, empID))
		if err != nil {
			return err
		}
		plain = p
		return audit(tx, siteID, empID, "PHOTO_VIEWED", c.UserID, photoID)
	})
	if errors.Is(err, sql.ErrNoRows) {
		s.writeError(w, http.StatusNotFound, "PHOTO_NOT_FOUND", "No such photo.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The photo could not be opened.", err)
		return
	}
	w.Header().Set("Content-Type", mime)
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", "inline")
	_, _ = w.Write(plain)
}

func (s *Server) deleteEmployeePhoto(w http.ResponseWriter, r *http.Request, siteID, empID, photoID string) {
	c := s.requireAdmin(w, r)
	if c == nil {
		return
	}
	if _, err := uuid.Parse(photoID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_PHOTO_ID", "Photo ID is not valid.", nil)
		return
	}
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		res, err := tx.Exec(`DELETE FROM employee_photos WHERE id=$1 AND site_id=$2 AND employee_id=$3`, photoID, siteID, empID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return sql.ErrNoRows
		}
		return audit(tx, siteID, empID, "PHOTO_DELETED", c.UserID, photoID)
	})
	if errors.Is(err, sql.ErrNoRows) {
		s.writeError(w, http.StatusNotFound, "PHOTO_NOT_FOUND", "No such photo.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The photo could not be deleted.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"ok": true})
}

// Limits for an employee's editable text fields (the same bound enrolment applies to the name).
const (
	maxEmployeeNameLen       = 128
	maxEmployeeDepartmentLen = 128
	maxEmployeeEditBodyBytes = 4096
)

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
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		res, err := tx.Exec(`UPDATE employees SET full_name=$3, department=$4 WHERE site_id=$1 AND employee_id=$2`,
			siteID, empID, req.FullName, req.Department)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return sql.ErrNoRows
		}
		return audit(tx, siteID, empID, "EMPLOYEE_UPDATED", c.UserID, "full_name,department")
	})
	if errors.Is(err, sql.ErrNoRows) {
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
	err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		if err := audit(tx, siteID, empID, "EMPLOYEE_DELETED", c.UserID, ""); err != nil {
			return err
		}
		res, err := tx.Exec(`DELETE FROM employees WHERE site_id=$1 AND employee_id=$2`, siteID, empID)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return sql.ErrNoRows
		}
		return nil
	})
	if errors.Is(err, sql.ErrNoRows) {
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
	sum := sha256.Sum256(raw)
	id := uuid.NewString()
	return s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		if _, err := tx.Exec(`INSERT INTO employee_photos (id, site_id, employee_id, sealed, mime_type, sha256, byte_size, quality, created_by)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb,$9) ON CONFLICT DO NOTHING`, id, siteID, empID, sealed, "image/"+format,
			hex.EncodeToString(sum[:]), len(raw), fmt.Sprintf(`{"width":%d,"height":%d}`, cfg.Width, cfg.Height), actor); err != nil {
			return err
		}
		return audit(tx, siteID, empID, "PHOTO_ADDED", actor, id)
	})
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
	type info struct {
		first string
		n     int
	}
	found := map[string]info{}
	_ = s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
		rows, err := tx.Query(`SELECT employee_id, count(*), (array_agg(id ORDER BY created_at))[1]::text FROM employee_photos WHERE site_id=$1 GROUP BY employee_id`, siteID)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id, first string
			var n int
			if err := rows.Scan(&id, &n, &first); err != nil {
				return err
			}
			found[id] = info{first, n}
		}
		return rows.Err()
	})
	for _, e := range list {
		if i, ok := found[e.EmployeeID]; ok {
			e.PhotoCount = i.n
			if admin {
				e.PrimaryPhotoID = i.first
			}
		}
	}
}
