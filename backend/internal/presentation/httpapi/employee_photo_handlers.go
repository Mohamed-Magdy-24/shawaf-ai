package httpapi

import (
	"bytes"
	"database/sql"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"time"

	"github.com/google/uuid"
)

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
