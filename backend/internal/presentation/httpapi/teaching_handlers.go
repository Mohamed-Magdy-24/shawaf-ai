package httpapi

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
	"unicode"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Teaching endpoints (site-scoped, behind withSiteAuth in routes.go):
//
//	GET    /sites/{id}/teaching/classes
//	POST   /sites/{id}/teaching/classes                 (admin)
//	PATCH  /sites/{id}/teaching/classes/{classId}       (admin)
//	DELETE /sites/{id}/teaching/classes/{classId}       (admin)
//	GET    /sites/{id}/teaching/classes/{classId}/examples
//	POST   /sites/{id}/teaching/classes/{classId}/examples   multipart upload or JSON evidence ref
//	PATCH  /sites/{id}/teaching/examples/{exampleId}    (admin: split/status = assignment)
//	DELETE /sites/{id}/teaching/examples/{exampleId}    (admin)
//	POST   /sites/{id}/teaching/examples/bulk           (admin: bulk split/status)
//	GET    /sites/{id}/teaching/assignments
//	PUT    /sites/{id}/teaching/assignments             (admin)
//	DELETE /sites/{id}/teaching/assignments/{id}        (admin)
//	GET    /sites/{id}/teaching/readiness
//	POST   /sites/{id}/teaching/retrain-request         (admin, governed)
//
// Writes that change what the system learns or acts on are admin-only and
// audit-logged. An operator may contribute example photos; they land
// pending until an admin approves and assigns a split.

const (
	maxTeachingBodyBytes   = 64 << 10
	maxTeachingUploadBytes = 8 << 20
	maxTeachingExamples    = 500
	maxTeachingBoxes       = 100
	// minGoldExamples is the smallest gold split that can judge a class at
	// all; readiness reports it, the gold gate itself stays authoritative.
	minGoldExamples = 10
)

var teachingSlugRe = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,99}$`)

// SlugifyTeachingName derives the stable machine slug from a display name.
// Arabic names slugify to empty; the caller then requires an explicit slug
// rather than inventing a transliteration.
func SlugifyTeachingName(name string) string {
	var b strings.Builder
	lastDash := false
	for _, r := range strings.ToLower(strings.TrimSpace(name)) {
		switch {
		case r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '_':
			b.WriteRune(r)
			lastDash = false
		case unicode.IsSpace(r) || r == '-':
			if b.Len() > 0 && !lastDash {
				b.WriteRune('_')
				lastDash = true
			}
		}
	}
	return strings.Trim(b.String(), "_")
}

func (s *Server) teachingGuard(w http.ResponseWriter, r *http.Request, admin bool) (*UserClaims, bool) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return nil, false
	}
	if s.teaching == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "teaching storage unavailable", nil)
		return nil, false
	}
	if admin && claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only an administrator can change teaching or assignments.", nil)
		return nil, false
	}
	return claims, true
}

func decodeTeachingJSON(w http.ResponseWriter, r *http.Request, dst interface{}) bool {
	dec := json.NewDecoder(io.LimitReader(r.Body, maxTeachingBodyBytes))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return false
	}
	return true
}

func validTeachingText(v string, max int) bool {
	return len([]rune(v)) <= max && !hasControlChars(v)
}

type teachingClassBody struct {
	Slug         string   `json:"slug"`
	DisplayName  string   `json:"display_name"`
	Kind         string   `json:"kind"`
	Definition   string   `json:"definition"`
	CountsWhen   string   `json:"counts_when"`
	DoesNotCount string   `json:"does_not_count"`
	Synonyms     []string `json:"synonyms"`
	Safety       bool     `json:"safety"`
	Status       string   `json:"status"`
}

func (b teachingClassBody) validate() string {
	if strings.TrimSpace(b.DisplayName) == "" || !validTeachingText(b.DisplayName, 200) {
		return "display_name is required (max 200 characters)."
	}
	switch b.Kind {
	case "", ports.TeachingKindObject, ports.TeachingKindViolation, ports.TeachingKindCount:
	default:
		return "kind must be object, violation or count."
	}
	switch b.Status {
	case "", ports.TeachingStatusDraft, ports.TeachingStatusActive, ports.TeachingStatusArchived:
	default:
		return "status must be draft, active or archived."
	}
	if !validTeachingText(b.Definition, 4000) || !validTeachingText(b.CountsWhen, 4000) ||
		!validTeachingText(b.DoesNotCount, 4000) {
		return "definition fields are too long."
	}
	if len(b.Synonyms) > 20 {
		return "at most 20 synonyms."
	}
	for _, syn := range b.Synonyms {
		if strings.TrimSpace(syn) == "" || !validTeachingText(syn, 100) {
			return "each synonym must be 1-100 characters."
		}
	}
	return ""
}

func (b teachingClassBody) toClass(siteID, actor string) ports.TeachingClass {
	kind := b.Kind
	if kind == "" {
		kind = ports.TeachingKindObject
	}
	status := b.Status
	if status == "" {
		status = ports.TeachingStatusDraft
	}
	syn := b.Synonyms
	if syn == nil {
		syn = []string{}
	}
	return ports.TeachingClass{
		SiteID: siteID, Slug: b.Slug, DisplayName: strings.TrimSpace(b.DisplayName),
		Kind: kind, Definition: b.Definition, CountsWhen: b.CountsWhen,
		DoesNotCount: b.DoesNotCount, Synonyms: syn, Safety: b.Safety,
		Status: status, CreatedBy: actor,
	}
}

func teachingClassJSON(c ports.TeachingClass) map[string]interface{} {
	return map[string]interface{}{
		"id": c.ID, "slug": c.Slug, "display_name": c.DisplayName, "kind": c.Kind,
		"definition": c.Definition, "counts_when": c.CountsWhen,
		"does_not_count": c.DoesNotCount, "synonyms": c.Synonyms,
		"safety": c.Safety, "status": c.Status,
		"created_at": c.CreatedAt.UTC().Format(time.RFC3339),
		"updated_at": c.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func teachingExampleJSON(e ports.TeachingExample) map[string]interface{} {
	return map[string]interface{}{
		"id": e.ID, "class_id": e.ClassID, "source": e.Source,
		"media_path": e.MediaPath, "sha256": e.SHA256, "boxes": e.Boxes,
		"split": e.Split, "status": e.Status, "note": e.Note,
		"created_at": e.CreatedAt.UTC().Format(time.RFC3339),
	}
}

func assignmentJSON(a ports.ClassAssignment) map[string]interface{} {
	return map[string]interface{}{
		"id": a.ID, "class_id": a.ClassID, "target_kind": a.TargetKind,
		"target_id": a.TargetID, "action": a.Action, "severity": a.Severity,
		"enabled": a.Enabled, "created_at": a.CreatedAt.UTC().Format(time.RFC3339),
	}
}

// handleSiteTeaching routes /api/v1/sites/{site}/teaching/...
func (s *Server) handleSiteTeaching(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	rest := parts[5:] // after api,v1,sites,{site},teaching
	switch {
	case len(rest) == 1 && rest[0] == "classes":
		switch r.Method {
		case http.MethodGet:
			s.handleListTeachingClasses(w, r, siteID)
		case http.MethodPost:
			s.handleCreateTeachingClass(w, r, siteID)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		}
	case len(rest) == 2 && rest[0] == "classes":
		switch r.Method {
		case http.MethodPatch:
			s.handleUpdateTeachingClass(w, r, siteID, rest[1])
		case http.MethodDelete:
			s.handleDeleteTeachingClass(w, r, siteID, rest[1])
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "PATCH or DELETE required", nil)
		}
	case len(rest) == 3 && rest[0] == "classes" && rest[2] == "examples":
		switch r.Method {
		case http.MethodGet:
			s.handleListTeachingExamples(w, r, siteID, rest[1])
		case http.MethodPost:
			s.handleAddTeachingExample(w, r, siteID, rest[1])
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		}
	case len(rest) == 2 && rest[0] == "examples" && rest[1] == "bulk" && r.Method == http.MethodPost:
		s.handleBulkTeachingExamples(w, r, siteID)
	case len(rest) == 2 && rest[0] == "examples":
		switch r.Method {
		case http.MethodPatch:
			s.handleUpdateTeachingExample(w, r, siteID, rest[1])
		case http.MethodDelete:
			s.handleDeleteTeachingExample(w, r, siteID, rest[1])
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "PATCH or DELETE required", nil)
		}
	case len(rest) == 1 && rest[0] == "assignments":
		switch r.Method {
		case http.MethodGet:
			s.handleListAssignments(w, r, siteID)
		case http.MethodPut:
			s.handlePutAssignment(w, r, siteID)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or PUT required", nil)
		}
	case len(rest) == 2 && rest[0] == "assignments" && r.Method == http.MethodDelete:
		s.handleDeleteAssignment(w, r, siteID, rest[1])
	case len(rest) == 1 && rest[0] == "readiness" && r.Method == http.MethodGet:
		s.handleTeachingReadiness(w, r, siteID)
	case len(rest) == 1 && rest[0] == "retrain-request" && r.Method == http.MethodPost:
		s.handleTeachingRetrainRequest(w, r, siteID)
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown teaching resource", nil)
	}
}

func (s *Server) handleListTeachingClasses(w http.ResponseWriter, r *http.Request, siteID string) {
	if _, ok := s.teachingGuard(w, r, false); !ok {
		return
	}
	classes, err := s.teaching.ListTeachingClasses(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read teaching classes.", err)
		return
	}
	out := make([]interface{}, 0, len(classes))
	for _, c := range classes {
		out = append(out, teachingClassJSON(c))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"classes": out})
}

func (s *Server) handleCreateTeachingClass(w http.ResponseWriter, r *http.Request, siteID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	var body teachingClassBody
	if !decodeTeachingJSON(w, r, &body) {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return
	}
	if msg := body.validate(); msg != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_CLASS", msg, nil)
		return
	}
	if body.Slug == "" {
		body.Slug = SlugifyTeachingName(body.DisplayName)
	}
	if !teachingSlugRe.MatchString(body.Slug) {
		s.writeError(w, http.StatusBadRequest, "INVALID_SLUG",
			"slug must be lowercase letters, digits, _ or - (required when the name has no Latin letters).", nil)
		return
	}
	created, err := s.teaching.CreateTeachingClass(r.Context(), body.toClass(siteID, claims.UserID))
	if errors.Is(err, ports.ErrConflict) {
		s.writeError(w, http.StatusConflict, "SLUG_TAKEN", "A class with that slug already exists in this site.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not create the class.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_CLASS_CREATED", created.ID,
		map[string]interface{}{"slug": created.Slug, "kind": created.Kind, "safety": created.Safety})
	s.writeJSON(w, http.StatusCreated, teachingClassJSON(created))
}

func (s *Server) handleUpdateTeachingClass(w http.ResponseWriter, r *http.Request, siteID, classID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	if _, err := uuid.Parse(classID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The class id is not valid.", nil)
		return
	}
	var body teachingClassBody
	if !decodeTeachingJSON(w, r, &body) {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return
	}
	if msg := body.validate(); msg != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_CLASS", msg, nil)
		return
	}
	updated, err := s.teaching.UpdateTeachingClass(r.Context(), siteID, classID, body.toClass(siteID, claims.UserID))
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "class not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not update the class.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_CLASS_UPDATED", updated.ID,
		map[string]interface{}{"slug": updated.Slug, "status": updated.Status})
	s.writeJSON(w, http.StatusOK, teachingClassJSON(updated))
}

func (s *Server) handleDeleteTeachingClass(w http.ResponseWriter, r *http.Request, siteID, classID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	if err := s.teaching.DeleteTeachingClass(r.Context(), siteID, classID); err != nil {
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "class not found", nil)
			return
		}
		s.fail(w, http.StatusInternalServerError, "Could not delete the class.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_CLASS_DELETED", classID, nil)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

func validTeachingBoxes(boxes []ports.TeachingBox) bool {
	if len(boxes) > maxTeachingBoxes {
		return false
	}
	for _, b := range boxes {
		for _, v := range []float64{b.X, b.Y, b.Width, b.Height} {
			if math.IsNaN(v) || math.IsInf(v, 0) || v < 0 || v > 1 {
				return false
			}
		}
		if b.Width == 0 || b.Height == 0 || b.X+b.Width > 1.0001 || b.Y+b.Height > 1.0001 {
			return false
		}
	}
	return true
}

func validSplitStatus(split, status string) bool {
	splitOK := split == ports.ExampleSplitUnassigned || split == ports.ExampleSplitTrain || split == ports.ExampleSplitGold
	statusOK := status == ports.ExamplePending || status == ports.ExampleApproved || status == ports.ExampleRejected
	return splitOK && statusOK
}

func (s *Server) handleListTeachingExamples(w http.ResponseWriter, r *http.Request, siteID, classID string) {
	if _, ok := s.teachingGuard(w, r, false); !ok {
		return
	}
	examples, err := s.teaching.ListTeachingExamples(r.Context(), siteID, classID, maxTeachingExamples)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read examples.", err)
		return
	}
	out := make([]interface{}, 0, len(examples))
	for _, e := range examples {
		out = append(out, teachingExampleJSON(e))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"examples": out})
}

// handleAddTeachingExample accepts either a multipart photo upload
// (file + boxes/split/note fields) or a JSON reference to an existing
// evidence frame inside this site's evidence folder.
func (s *Server) handleAddTeachingExample(w http.ResponseWriter, r *http.Request, siteID, classID string) {
	claims, ok := s.teachingGuard(w, r, false)
	if !ok {
		return
	}
	if _, err := uuid.Parse(classID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The class id is not valid.", nil)
		return
	}
	example := ports.TeachingExample{
		SiteID: siteID, ClassID: classID, Source: ports.ExampleSourceUpload,
		Split: ports.ExampleSplitUnassigned, Status: ports.ExamplePending,
		Boxes: []ports.TeachingBox{}, CreatedBy: claims.UserID,
	}
	if strings.HasPrefix(r.Header.Get("Content-Type"), "multipart/form-data") {
		r.Body = http.MaxBytesReader(w, r.Body, maxTeachingUploadBytes+(1<<20))
		if err := r.ParseMultipartForm(1 << 20); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_UPLOAD", "The upload is not valid or is too large (max 8 MB).", nil)
			return
		}
		file, _, err := r.FormFile("file")
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "FILE_REQUIRED", "A photo file is required.", nil)
			return
		}
		defer file.Close()
		data, err := io.ReadAll(io.LimitReader(file, maxTeachingUploadBytes+1))
		if err != nil || len(data) == 0 || len(data) > maxTeachingUploadBytes {
			s.writeError(w, http.StatusBadRequest, "INVALID_UPLOAD", "The photo must be 1 byte to 8 MB.", nil)
			return
		}
		ext := ""
		switch {
		case len(data) > 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF:
			ext = ".jpg"
		case len(data) > 8 && string(data[1:4]) == "PNG":
			ext = ".png"
		default:
			s.writeError(w, http.StatusBadRequest, "INVALID_IMAGE", "Only JPEG or PNG photos are accepted.", nil)
			return
		}
		sum := sha256.Sum256(data)
		example.SHA256 = hex.EncodeToString(sum[:])
		rel := filepath.Join(siteID, "teaching", example.SHA256+ext)
		full := filepath.Join(s.evidenceDir, rel)
		if err := os.MkdirAll(filepath.Dir(full), 0o750); err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not store the photo.", err)
			return
		}
		if _, err := os.Stat(full); errors.Is(err, os.ErrNotExist) {
			if err := os.WriteFile(full, data, 0o640); err != nil {
				s.fail(w, http.StatusInternalServerError, "Could not store the photo.", err)
				return
			}
		}
		example.MediaPath = filepath.ToSlash(rel)
		example.Note = r.FormValue("note")
		if raw := r.FormValue("boxes"); raw != "" {
			if err := json.Unmarshal([]byte(raw), &example.Boxes); err != nil {
				s.writeError(w, http.StatusBadRequest, "INVALID_BOXES", "boxes must be a JSON array of normalized boxes.", nil)
				return
			}
		}
		if v := r.FormValue("split"); v != "" {
			example.Split = v
		}
	} else {
		var body struct {
			MediaPath string              `json:"media_path"`
			Source    string              `json:"source"`
			Boxes     []ports.TeachingBox `json:"boxes"`
			Split     string              `json:"split"`
			Note      string              `json:"note"`
		}
		if !decodeTeachingJSON(w, r, &body) {
			s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
			return
		}
		clean := filepath.ToSlash(filepath.Clean(body.MediaPath))
		if clean == "." || strings.HasPrefix(clean, "../") || filepath.IsAbs(clean) ||
			!strings.HasPrefix(clean, siteID+"/") {
			s.writeError(w, http.StatusBadRequest, "INVALID_MEDIA_PATH",
				"media_path must be an evidence path inside this site's folder.", nil)
			return
		}
		example.MediaPath = clean
		example.Source = ports.ExampleSourceEvidence
		if body.Source == ports.ExampleSourceReview {
			example.Source = ports.ExampleSourceReview
		}
		example.Boxes = body.Boxes
		example.Note = body.Note
		if body.Split != "" {
			example.Split = body.Split
		}
	}
	if example.Boxes == nil {
		example.Boxes = []ports.TeachingBox{}
	}
	if !validTeachingBoxes(example.Boxes) {
		s.writeError(w, http.StatusBadRequest, "INVALID_BOXES",
			"Each box needs x,y,width,height within 0..1 and the box inside the image.", nil)
		return
	}
	if !validSplitStatus(example.Split, example.Status) || !validTeachingText(example.Note, 1000) {
		s.writeError(w, http.StatusBadRequest, "INVALID_EXAMPLE", "split must be unassigned, train or gold.", nil)
		return
	}
	// Only an admin's own examples start approved; everyone else's wait.
	if claims.Role == "admin" && example.Split != ports.ExampleSplitUnassigned {
		example.Status = ports.ExampleApproved
	}
	created, err := s.teaching.AddTeachingExample(r.Context(), example)
	if errors.Is(err, ports.ErrConflict) {
		s.writeError(w, http.StatusConflict, "DUPLICATE_EXAMPLE", "That exact photo is already an example of this class.", nil)
		return
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "class not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not save the example.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_EXAMPLE_ADDED", created.ID,
		map[string]interface{}{"class_id": classID, "split": created.Split, "status": created.Status, "boxes": len(created.Boxes)})
	s.writeJSON(w, http.StatusCreated, teachingExampleJSON(created))
}

func (s *Server) handleUpdateTeachingExample(w http.ResponseWriter, r *http.Request, siteID, exampleID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	var body struct {
		Split  string `json:"split"`
		Status string `json:"status"`
	}
	if !decodeTeachingJSON(w, r, &body) || !validSplitStatus(body.Split, body.Status) {
		s.writeError(w, http.StatusBadRequest, "INVALID_EXAMPLE",
			"split must be unassigned/train/gold and status pending/approved/rejected.", nil)
		return
	}
	updated, err := s.teaching.UpdateTeachingExample(r.Context(), siteID, exampleID, body.Split, body.Status)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "example not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not update the example.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_EXAMPLE_ASSIGNED", exampleID,
		map[string]interface{}{"split": body.Split, "status": body.Status})
	s.writeJSON(w, http.StatusOK, teachingExampleJSON(updated))
}

func (s *Server) handleBulkTeachingExamples(w http.ResponseWriter, r *http.Request, siteID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	var body struct {
		IDs    []string `json:"ids"`
		Split  string   `json:"split"`
		Status string   `json:"status"`
	}
	if !decodeTeachingJSON(w, r, &body) || len(body.IDs) == 0 || len(body.IDs) > maxTeachingExamples ||
		!validSplitStatus(body.Split, body.Status) {
		s.writeError(w, http.StatusBadRequest, "INVALID_EXAMPLE",
			"ids (1-500), a valid split and a valid status are required.", nil)
		return
	}
	updated := 0
	for _, id := range body.IDs {
		if _, err := uuid.Parse(id); err != nil {
			continue
		}
		if _, err := s.teaching.UpdateTeachingExample(r.Context(), siteID, id, body.Split, body.Status); err == nil {
			updated++
		} else if !errors.Is(err, ports.ErrNotFound) {
			s.fail(w, http.StatusInternalServerError, "Could not update the examples.", err)
			return
		}
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_EXAMPLES_BULK_ASSIGNED", siteID,
		map[string]interface{}{"requested": len(body.IDs), "updated": updated, "split": body.Split, "status": body.Status})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"updated": updated, "requested": len(body.IDs)})
}

func (s *Server) handleDeleteTeachingExample(w http.ResponseWriter, r *http.Request, siteID, exampleID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	if err := s.teaching.DeleteTeachingExample(r.Context(), siteID, exampleID); err != nil {
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "example not found", nil)
			return
		}
		s.fail(w, http.StatusInternalServerError, "Could not delete the example.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_EXAMPLE_DELETED", exampleID, nil)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

func (s *Server) handleListAssignments(w http.ResponseWriter, r *http.Request, siteID string) {
	if _, ok := s.teachingGuard(w, r, false); !ok {
		return
	}
	rows, err := s.teaching.ListClassAssignments(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read assignments.", err)
		return
	}
	out := make([]interface{}, 0, len(rows))
	for _, a := range rows {
		out = append(out, assignmentJSON(a))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"assignments": out})
}

func (s *Server) handlePutAssignment(w http.ResponseWriter, r *http.Request, siteID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	var body struct {
		ClassID    string `json:"class_id"`
		TargetKind string `json:"target_kind"`
		TargetID   string `json:"target_id"`
		Action     string `json:"action"`
		Severity   string `json:"severity"`
		Enabled    *bool  `json:"enabled"`
	}
	if !decodeTeachingJSON(w, r, &body) {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return
	}
	if _, err := uuid.Parse(body.ClassID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "class_id is not valid.", nil)
		return
	}
	targetOK := body.TargetKind == ports.AssignTargetZone || body.TargetKind == ports.AssignTargetCamera ||
		body.TargetKind == ports.AssignTargetSite
	actionOK := body.Action == ports.AssignActionWatch || body.Action == ports.AssignActionCount ||
		body.Action == ports.AssignActionViolation || body.Action == ports.AssignActionIgnore
	if body.Severity == "" {
		body.Severity = "routine"
	}
	severityOK := body.Severity == "routine" || body.Severity == "elevated" || body.Severity == "critical"
	if !targetOK || !actionOK || !severityOK || !validTeachingText(body.TargetID, 200) ||
		(body.TargetKind != ports.AssignTargetSite && strings.TrimSpace(body.TargetID) == "") {
		s.writeError(w, http.StatusBadRequest, "INVALID_ASSIGNMENT",
			"target_kind zone/camera/site, action watch/count/violation/ignore, and a target_id (except site) are required.", nil)
		return
	}
	// A zone assignment must name a real floor zone of this site.
	if body.TargetKind == ports.AssignTargetZone && s.floorPlan != nil {
		if _, err := s.floorPlan.FloorZone(r.Context(), siteID, body.TargetID); err != nil {
			s.writeError(w, http.StatusBadRequest, "UNKNOWN_ZONE", "That zone does not exist in this site.", nil)
			return
		}
	}
	enabled := true
	if body.Enabled != nil {
		enabled = *body.Enabled
	}
	created, err := s.teaching.PutClassAssignment(r.Context(), ports.ClassAssignment{
		SiteID: siteID, ClassID: body.ClassID, TargetKind: body.TargetKind,
		TargetID: body.TargetID, Action: body.Action, Severity: body.Severity,
		Enabled: enabled, CreatedBy: claims.UserID,
	})
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "class not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not save the assignment.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_CLASS_ASSIGNED", created.ID,
		map[string]interface{}{"class_id": body.ClassID, "target_kind": body.TargetKind,
			"target_id": body.TargetID, "action": body.Action, "enabled": enabled})
	s.writeJSON(w, http.StatusOK, assignmentJSON(created))
}

func (s *Server) handleDeleteAssignment(w http.ResponseWriter, r *http.Request, siteID, assignmentID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	if err := s.teaching.DeleteClassAssignment(r.Context(), siteID, assignmentID); err != nil {
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "assignment not found", nil)
			return
		}
		s.fail(w, http.StatusInternalServerError, "Could not delete the assignment.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_ASSIGNMENT_DELETED", assignmentID, nil)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

func readinessJSON(rows []ports.ClassReadiness, threshold int) []interface{} {
	out := make([]interface{}, 0, len(rows))
	for _, r := range rows {
		out = append(out, map[string]interface{}{
			"class_id": r.ClassID, "slug": r.Slug, "display_name": r.DisplayName,
			"approved_train": r.ApprovedTrain, "approved_gold": r.ApprovedGold,
			"pending": r.Pending, "rejected": r.Rejected, "assignments": r.Assignments,
			"train_needed": max(0, threshold-r.ApprovedTrain),
			"gold_needed":  max(0, minGoldExamples-r.ApprovedGold),
			"ready":        r.ApprovedTrain >= threshold && r.ApprovedGold >= minGoldExamples,
		})
	}
	return out
}

func (s *Server) handleTeachingReadiness(w http.ResponseWriter, r *http.Request, siteID string) {
	if _, ok := s.teachingGuard(w, r, false); !ok {
		return
	}
	rows, err := s.teaching.TeachingReadiness(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read readiness.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"threshold": learningRetrainThreshold(), "min_gold": minGoldExamples,
		"classes": readinessJSON(rows, learningRetrainThreshold()),
	})
}

// handleTeachingRetrainRequest records the operator's request and runs the
// same governed trigger a review decision runs. It never deploys or
// bypasses the gold gate; the response says honestly whether a job is open.
func (s *Server) handleTeachingRetrainRequest(w http.ResponseWriter, r *http.Request, siteID string) {
	claims, ok := s.teachingGuard(w, r, true)
	if !ok {
		return
	}
	rows, err := s.teaching.TeachingReadiness(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read readiness.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "TEACHING_RETRAIN_REQUESTED", siteID,
		map[string]interface{}{"classes": len(rows)})
	s.maybeTriggerRetrain(r)
	open := []interface{}{}
	if s.learningLoop != nil {
		jobs, err := s.learningLoop.ListRetrainJobs(r.Context(), 5)
		if err == nil {
			for _, j := range jobs {
				if j.Status == ports.RetrainJobQueued || j.Status == "claimed" {
					open = append(open, retrainJobJSON(j))
				}
			}
		}
	}
	s.writeJSON(w, http.StatusAccepted, map[string]interface{}{
		"requested": true, "open_jobs": open,
		"threshold": learningRetrainThreshold(),
		"classes":   readinessJSON(rows, learningRetrainThreshold()),
		"note": "A retrain job opens when a class reaches the decided-example threshold. " +
			"The candidate still has to pass the gold gate before promotion; nothing deploys from this request.",
	})
}
