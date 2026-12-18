package httpapi

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/textnorm"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

// Column widths and bounds from migration 00036, enforced at the door so
// a request the table would refuse earns a 400 here instead of a failed
// insert.
const (
	maxBusinessIDLen = 100 // persons.business_id VARCHAR(100)
	maxFullNameLen   = 200 // persons.full_name VARCHAR(200)
	maxDoorIDLen     = 100 // dwell_episodes.door_id VARCHAR(100)
	maxClusterRefLen = 200 // dwell_episodes.cluster_ref VARCHAR(200)
	// maxEmbeddingDims bounds one face embedding. Production face models
	// emit a few hundred floats; the bound exists so a malformed payload
	// cannot park megabytes in the registry, not to fit one model.
	maxEmbeddingDims = 4096
	// maxDwellEpisode bounds one dwell episode. A longer "stay" is a
	// door machine that never saw the exit crossing, not dwell data.
	maxDwellEpisode = 24 * time.Hour
)

// personPhotoAAD binds a sealed person photo to its registry entry, in
// its own namespace so an employee photo and a person photo can never be
// swapped for one another.
func personPhotoAAD(siteID, personID string) []byte {
	return []byte(siteID + "|person|" + personID)
}

func personJSON(p ports.Person) map[string]interface{} {
	var photoID interface{}
	if p.PhotoID != "" {
		photoID = p.PhotoID
	}
	return map[string]interface{}{
		"id":              p.ID,
		"site_id":         p.SiteID,
		"business_id":     p.BusinessID,
		"full_name":       p.FullName,
		"photo_id":        photoID,
		"has_embedding":   p.HasEmbedding,
		"violation_count": p.ViolationCount,
		"enrolled_by":     p.EnrolledBy,
		"role": map[string]interface{}{
			"id": p.RoleID, "name": p.RoleName, "is_system": p.RoleIsSystem,
		},
		"created_at": p.CreatedAt.UTC().Format(time.RFC3339),
		"updated_at": p.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func attributionJSON(v ports.ViolationAttribution) map[string]interface{} {
	var personID, source, confidence interface{}
	if v.PersonID != "" {
		personID = v.PersonID
	}
	if v.MatchSource != "" {
		source = v.MatchSource
	}
	if v.MatchConfidence != nil {
		confidence = *v.MatchConfidence
	}
	return map[string]interface{}{
		"violation_id":     v.ID,
		"person_id":        personID,
		"match_source":     source,
		"match_confidence": confidence,
		"has_snapshot":     v.SnapshotPath != "",
	}
}

// validPersonField checks one operator-typed registry field against its
// column: non-empty once trimmed, within width, no control characters.
func validPersonField(v string, maxLen int) bool {
	v = strings.TrimSpace(v)
	return v != "" && len([]rune(v)) <= maxLen && !hasControlChars(v)
}

// sealFaceEmbedding validates one embedding payload and seals it for
// storage. The embedding itself is never echoed back: enrollment is
// write-only.
func sealFaceEmbedding(dims []float64) (string, error) {
	if len(dims) == 0 || len(dims) > maxEmbeddingDims {
		return "", errors.New("embedding size out of range")
	}
	for _, v := range dims {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return "", errors.New("embedding contains a non-finite value")
		}
	}
	raw, err := json.Marshal(dims)
	if err != nil {
		return "", err
	}
	return crypto.EncryptPersonEmbedding(string(raw))
}

// handleSitePersonRegistry routes /api/v1/sites/{site}/person-registry...
// The registry is the governed enrollment surface: a person exists here
// only because an operator put them here, and every mutation is audited.
func (s *Server) handleSitePersonRegistry(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.personRegistry == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	rest := parts[5:]
	switch {
	case len(rest) == 0:
		switch r.Method {
		case http.MethodGet:
			s.handleListPersons(w, r, siteID)
		case http.MethodPost:
			s.handleCreatePerson(w, r, siteID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		}
	case len(rest) == 1 && rest[0] == "enroll-from-violation":
		if r.Method != http.MethodPost {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
			return
		}
		s.handleEnrollFromViolation(w, r, siteID, claims)
	case len(rest) == 1:
		personID := rest[0]
		if _, err := uuid.Parse(personID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The person id is not valid.", nil)
			return
		}
		switch r.Method {
		case http.MethodGet:
			s.handleGetPerson(w, r, siteID, personID)
		case http.MethodPatch:
			s.handleUpdatePerson(w, r, siteID, personID, claims)
		case http.MethodDelete:
			s.handleDeletePerson(w, r, siteID, personID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET, PATCH or DELETE required", nil)
		}
	case len(rest) == 2 && rest[1] == "dwell":
		personID := rest[0]
		if _, err := uuid.Parse(personID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The person id is not valid.", nil)
			return
		}
		if r.Method != http.MethodGet {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
			return
		}
		s.handlePersonDwell(w, r, siteID, personID)
	case len(rest) == 2 && rest[1] == "track":
		personID := rest[0]
		if _, err := uuid.Parse(personID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The person id is not valid.", nil)
			return
		}
		switch r.Method {
		case http.MethodGet:
			s.handleGetPersonTrack(w, r, siteID, personID)
		case http.MethodPost:
			s.handleStartPersonTrack(w, r, siteID, personID, claims)
		case http.MethodDelete:
			s.handleStopPersonTrack(w, r, siteID, personID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET, POST or DELETE required", nil)
		}
	case len(rest) == 2 && rest[1] == "photo":
		personID := rest[0]
		if _, err := uuid.Parse(personID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The person id is not valid.", nil)
			return
		}
		switch r.Method {
		case http.MethodPost:
			s.handlePersonPhotoUpload(w, r, siteID, personID, claims)
		case http.MethodGet:
			s.handlePersonPhotoView(w, r, siteID, personID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		}
	case len(rest) == 4 && rest[1] == "violations" && (rest[3] == "link" || rest[3] == "unlink"):
		personID, violationID := rest[0], rest[2]
		if _, err := uuid.Parse(personID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The person id is not valid.", nil)
			return
		}
		if _, err := uuid.Parse(violationID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The violation id is not valid.", nil)
			return
		}
		if r.Method != http.MethodPost {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
			return
		}
		if rest[3] == "link" {
			s.handleLinkViolation(w, r, siteID, personID, violationID, claims)
		} else {
			s.handleUnlinkViolation(w, r, siteID, personID, violationID, claims)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown person registry resource", nil)
	}
}

type personBody struct {
	BusinessID    string     `json:"business_id"`
	FullName      string     `json:"full_name"`
	FaceEmbedding *[]float64 `json:"face_embedding"`
	// RoleID is optional: omitted enrollment lands in the seeded Worker
	// role, the restrictive default.
	RoleID string `json:"role_id"`
}

func (s *Server) decodePersonBody(w http.ResponseWriter, r *http.Request, body interface{}) bool {
	dec := json.NewDecoder(io.LimitReader(r.Body, 256<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(body); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return false
	}
	return true
}

// writeEnrollError maps an enrollment failure onto the response. It
// answers false when the caller should stop.
func (s *Server) writeEnrollError(w http.ResponseWriter, err error) bool {
	if err == nil {
		return true
	}
	if errors.Is(err, ports.ErrPersonExists) {
		s.writeError(w, http.StatusConflict, "PERSON_EXISTS", "This business id is already enrolled in this site.", nil)
		return false
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site not found", nil)
		return false
	}
	s.fail(w, http.StatusInternalServerError, "Could not enroll the person.", err)
	return false
}

func (s *Server) handleCreatePerson(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims) {
	var body personBody
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	person, err := s.enrollPerson(r, siteID, claims, body)
	if err != nil {
		var bodyErr *personBodyError
		if errors.As(err, &bodyErr) {
			s.writeError(w, http.StatusBadRequest, bodyErr.code, bodyErr.message, nil)
			return
		}
		s.writeEnrollError(w, err)
		return
	}
	s.writeJSON(w, http.StatusCreated, personJSON(person))
}

// personBodyError is an enrollment body that failed validation (bad
// business id, name or embedding); the store is never reached. It
// carries the specific error code the response should use.
type personBodyError struct{ code, message string }

func (e *personBodyError) Error() string { return e.message }

// enrollPerson validates and stores one enrollment, auditing it. Shared
// by direct creation and (for its identity half) enroll-from-violation.
func (s *Server) enrollPerson(r *http.Request, siteID string, claims *UserClaims, body personBody) (ports.Person, error) {
	businessID := textnorm.NFC(body.BusinessID)
	fullName := textnorm.NFC(body.FullName)
	if !validPersonField(businessID, maxBusinessIDLen) {
		return ports.Person{}, &personBodyError{"INVALID_BUSINESS_ID", "A business id of at most 100 characters is required."}
	}
	if !validPersonField(fullName, maxFullNameLen) {
		return ports.Person{}, &personBodyError{"INVALID_FULL_NAME", "A full name of at most 200 characters is required."}
	}
	if body.RoleID != "" {
		if _, err := uuid.Parse(body.RoleID); err != nil {
			return ports.Person{}, &personBodyError{"INVALID_ROLE_ID", "The role id is not valid."}
		}
	}
	embeddingEnc := ""
	if body.FaceEmbedding != nil {
		sealed, err := sealFaceEmbedding(*body.FaceEmbedding)
		if err != nil {
			return ports.Person{}, &personBodyError{"INVALID_EMBEDDING", "The face embedding is not valid."}
		}
		embeddingEnc = sealed
	}
	person, err := s.personRegistry.CreateRegistryPerson(r.Context(), siteID, ports.Person{
		BusinessID: businessID, FullName: fullName, EnrolledBy: claims.UserID, RoleID: body.RoleID,
	}, embeddingEnc)
	if err != nil {
		return ports.Person{}, err
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_ENROLLED", "person", map[string]interface{}{
		"person_id": person.ID, "business_id": person.BusinessID, "operator": claims.FullName,
		"role_id": person.RoleID, "role_name": person.RoleName,
	})
	return person, nil
}

func (s *Server) handleListPersons(w http.ResponseWriter, r *http.Request, siteID string) {
	roleFilter := r.URL.Query().Get("role_id")
	if roleFilter != "" {
		if _, err := uuid.Parse(roleFilter); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ROLE_ID", "The role id is not valid.", nil)
			return
		}
	}
	persons, err := s.personRegistry.ListRegistryPersons(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person registry.", err)
		return
	}
	out := make([]interface{}, 0, len(persons))
	for _, p := range persons {
		if roleFilter != "" && p.RoleID != roleFilter {
			continue
		}
		out = append(out, personJSON(p))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"persons": out})
}

func (s *Server) handleGetPerson(w http.ResponseWriter, r *http.Request, siteID, personID string) {
	person, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, personJSON(person))
}

func (s *Server) handleUpdatePerson(w http.ResponseWriter, r *http.Request, siteID, personID string, claims *UserClaims) {
	var body struct {
		FullName      *string    `json:"full_name"`
		FaceEmbedding *[]float64 `json:"face_embedding"`
		RoleID        *string    `json:"role_id"`
	}
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	if body.FullName == nil && body.FaceEmbedding == nil && body.RoleID == nil {
		s.writeError(w, http.StatusBadRequest, "EMPTY_UPDATE", "Nothing to update: send full_name, face_embedding and/or role_id.", nil)
		return
	}
	if body.RoleID != nil {
		if _, err := uuid.Parse(*body.RoleID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ROLE_ID", "The role id is not valid.", nil)
			return
		}
		if s.personRoles == nil {
			s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
			return
		}
	}
	fields := []string{}
	var fullName *string
	if body.FullName != nil {
		name := textnorm.NFC(*body.FullName)
		if !validPersonField(name, maxFullNameLen) {
			s.writeError(w, http.StatusBadRequest, "INVALID_FULL_NAME", "A full name of at most 200 characters is required.", nil)
			return
		}
		fullName = &name
		fields = append(fields, "full_name")
	}
	var embeddingEnc *string
	if body.FaceEmbedding != nil {
		sealed, err := sealFaceEmbedding(*body.FaceEmbedding)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_EMBEDDING", "The face embedding is not valid.", nil)
			return
		}
		embeddingEnc = &sealed
		fields = append(fields, "face_embedding")
	}
	// A role-only update still passes through the registry update so the
	// person existence check and the response shape stay one path.
	person, err := s.personRegistry.UpdateRegistryPerson(r.Context(), siteID, personID, fullName, embeddingEnc)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not update the person.", err)
		return
	}
	if body.RoleID != nil && *body.RoleID != person.RoleID {
		previous, err := s.personRoles.AssignPersonRole(r.Context(), siteID, personID, *body.RoleID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "role not found in this site", nil)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not assign the role.", err)
			return
		}
		fields = append(fields, "role_id")
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_ROLE_ASSIGNED", "person", map[string]interface{}{
			"person_id": personID, "business_id": person.BusinessID,
			"previous_role_id": previous, "role_id": *body.RoleID, "operator": claims.FullName,
		})
		if fresh, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID); err == nil {
			person = fresh
		}
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_UPDATED", "person", map[string]interface{}{
		"person_id": personID, "business_id": person.BusinessID, "fields": fields, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, personJSON(person))
}

// handleDeletePerson removes one enrollment. Admin-only, like every
// biometric write in the platform: removal destroys biometric material
// and unwinds the person's attributions and dwell record with it (the
// store does all of it in one transaction), and it is audited.
func (s *Server) handleDeletePerson(w http.ResponseWriter, r *http.Request, siteID, personID string, claims *UserClaims) {
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "ADMIN_ONLY", "Only an administrator can do this.", nil)
		return
	}
	person, err := s.personRegistry.DeleteRegistryPerson(r.Context(), siteID, personID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not remove the person.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_REMOVED", "person", map[string]interface{}{
		"person_id": personID, "business_id": person.BusinessID, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

// handlePersonDwell serves one person's dwell record: the totals and
// the individual completed episodes at the site's dwell doors, newest
// first. Episodes exist only as entry/exit pairs — there is no live
// "still inside" state to report, by construction (door crossings only).
func (s *Server) handlePersonDwell(w http.ResponseWriter, r *http.Request, siteID, personID string) {
	person, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	summary, episodes, err := s.personRegistry.PersonDwell(r.Context(), siteID, person.BusinessID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the dwell history.", err)
		return
	}
	out := make([]interface{}, 0, len(episodes))
	for _, ep := range episodes {
		out = append(out, map[string]interface{}{
			"id":             ep.ID,
			"door_id":        ep.DoorID,
			"door_name":      ep.DoorName,
			"entered_at":     ep.EnteredAt.UTC().Format(time.RFC3339),
			"exited_at":      ep.ExitedAt.UTC().Format(time.RFC3339),
			"duration_sec":   ep.DurationSec,
			"over_threshold": ep.OverThreshold,
			"limit_sec":      ep.LimitSec,
			"over_limit":     ep.OverLimit,
			"role_name":      ep.RoleName,
			"rule_code":      ep.RuleCode,
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"summary": map[string]interface{}{
			"visits":         summary.Visits,
			"total_sec":      summary.TotalSec,
			"over_threshold": summary.OverThreshold,
			"over_limit":     summary.OverLimit,
			"longest_sec":    summary.LongestSec,
		},
		"episodes": out,
	})
}

// handleEnrollFromViolation enrolls the person behind one violation: the
// violation's own snapshot becomes the enrollment photo, and the
// violation is attributed to the new person in the same action. It is
// admin-only — it creates biometric enrollment material.
func (s *Server) handleEnrollFromViolation(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims) {
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "ADMIN_ONLY", "Only an administrator can do this.", nil)
		return
	}
	var body struct {
		ViolationID   string     `json:"violation_id"`
		BusinessID    string     `json:"business_id"`
		FullName      string     `json:"full_name"`
		FaceEmbedding *[]float64 `json:"face_embedding"`
		ClusterRef    string     `json:"cluster_ref"`
		RoleID        string     `json:"role_id"`
	}
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	if _, err := uuid.Parse(body.ViolationID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The violation id is not valid.", nil)
		return
	}
	if body.ClusterRef != "" && !validPersonField(body.ClusterRef, maxClusterRefLen) {
		s.writeError(w, http.StatusBadRequest, "INVALID_CLUSTER_REF", "The cluster reference is not valid.", nil)
		return
	}
	violation, err := s.personRegistry.FindViolationAttribution(r.Context(), siteID, body.ViolationID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the violation.", err)
		return
	}
	if violation.PersonID != "" {
		s.writeError(w, http.StatusConflict, "ALREADY_LINKED", "This violation is already attributed to a person; link or unlink it instead of enrolling.", nil)
		return
	}
	if violation.SnapshotPath == "" {
		s.writeError(w, http.StatusUnprocessableEntity, "NO_SNAPSHOT", "This violation has no snapshot to enroll from.", nil)
		return
	}
	// Read and sanitise the snapshot before anything is stored, so a
	// missing or unusable frame leaves no half-enrollment behind.
	raw, ok := s.readSiteEvidence(w, r, siteID, violation.SnapshotPath)
	if !ok {
		return
	}
	photo, reason := sanitizePhoto(raw)
	if reason != "" {
		s.writeError(w, http.StatusUnprocessableEntity, "UNUSABLE_SNAPSHOT", "The violation snapshot cannot be used as an enrollment photo: "+reason+".", nil)
		return
	}
	person, err := s.enrollPerson(r, siteID, claims, personBody{
		BusinessID: body.BusinessID, FullName: body.FullName, FaceEmbedding: body.FaceEmbedding,
		RoleID: body.RoleID,
	})
	if err != nil {
		var bodyErr *personBodyError
		if errors.As(err, &bodyErr) {
			s.writeError(w, http.StatusBadRequest, bodyErr.code, bodyErr.message, nil)
			return
		}
		s.writeEnrollError(w, err)
		return
	}
	if err := s.storePersonPhoto(r, siteID, person, photo, claims.UserID); err != nil {
		s.fail(w, http.StatusInternalServerError, "The person was enrolled but the snapshot could not be stored as their photo.", err)
		return
	}
	if err := s.personRegistry.SetViolationAttribution(r.Context(), siteID, body.ViolationID,
		person.BusinessID, ports.PersonMatchManual, nil); err != nil {
		s.fail(w, http.StatusInternalServerError, "The person was enrolled but the violation could not be linked.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_VIOLATION_LINKED", "person", map[string]interface{}{
		"person_id": person.ID, "business_id": person.BusinessID, "violation_id": body.ViolationID,
		"source": "enroll_from_violation", "operator": claims.FullName,
	})
	if body.ClusterRef != "" {
		if _, err := s.personRegistry.AttributeDwellCluster(r.Context(), siteID, body.ClusterRef, person.BusinessID); err != nil {
			s.fail(w, http.StatusInternalServerError, "The person was enrolled but the dwell history could not be attributed.", err)
			return
		}
	}
	fresh, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, person.ID)
	if err == nil {
		person = fresh
	}
	s.writeJSON(w, http.StatusCreated, personJSON(person))
}

// readSiteEvidence reads one evidence file from inside the site's own
// evidence folder, with the same containment discipline as the learning
// snapshot handler: the stored path is followed only while it stays
// under the tenant folder. It answers the request itself on failure.
func (s *Server) readSiteEvidence(w http.ResponseWriter, r *http.Request, siteID, relPath string) ([]byte, bool) {
	raw, ok := s.readSiteEvidenceBytes(siteID, relPath)
	if !ok {
		s.writeError(w, http.StatusUnprocessableEntity, "NO_SNAPSHOT", "This violation's snapshot is not available.", nil)
		return nil, false
	}
	return raw, true
}

// readSiteEvidenceBytes is readSiteEvidence without answering the
// request, for callers where a missing snapshot degrades gracefully
// instead of failing the action (enroll-from-alert).
func (s *Server) readSiteEvidenceBytes(siteID, relPath string) ([]byte, bool) {
	root, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, siteID))
	if err != nil {
		return nil, false
	}
	clean := filepath.Clean(relPath)
	if filepath.IsAbs(clean) || strings.HasPrefix(clean, "..") {
		return nil, false
	}
	full, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, clean))
	if err != nil {
		return nil, false
	}
	if rel, err := filepath.Rel(root, full); err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
		return nil, false
	}
	raw, err := os.ReadFile(full)
	if err != nil {
		return nil, false
	}
	return raw, true
}

// storePersonPhoto seals one sanitised photo and stores it as the
// person's current photo, auditing the addition.
func (s *Server) storePersonPhoto(r *http.Request, siteID string, person ports.Person, photo []byte, actor string) error {
	vault, err := s.photoSeal()
	if err != nil {
		return err
	}
	sealed, err := vault.Seal(photo, personPhotoAAD(siteID, person.ID))
	if err != nil {
		return err
	}
	mime := http.DetectContentType(photo)
	sum := sha256.Sum256(photo)
	if _, err := s.personRegistry.SavePersonPhoto(r.Context(), siteID, person.ID, sealed, mime,
		hex.EncodeToString(sum[:]), len(photo), actor); err != nil {
		return err
	}
	s.LogAuditAction(r.Context(), siteID, actor, "PERSON_PHOTO_ADDED", "person", map[string]interface{}{
		"person_id": person.ID, "business_id": person.BusinessID,
	})
	return nil
}

// handlePersonPhotoUpload stores an operator-supplied enrollment photo.
// Admin-only, like every biometric write in the platform.
func (s *Server) handlePersonPhotoUpload(w http.ResponseWriter, r *http.Request, siteID, personID string, claims *UserClaims) {
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "ADMIN_ONLY", "Only an administrator can do this.", nil)
		return
	}
	person, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadRequest)
	if err := r.ParseMultipartForm(maxUploadRequest); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_UPLOAD", "The upload could not be read.", nil)
		return
	}
	fh := firstFormFile(r, "photo")
	if fh == nil {
		s.writeError(w, http.StatusBadRequest, "PHOTO_REQUIRED", "A photo file is required.", nil)
		return
	}
	photo, reason := readPhoto(fh)
	if reason != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_PHOTO", "The photo was refused: "+reason+".", nil)
		return
	}
	if err := s.storePersonPhoto(r, siteID, person, photo, claims.UserID); err != nil {
		s.fail(w, http.StatusInternalServerError, "The photo could not be stored.", err)
		return
	}
	fresh, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	s.writeJSON(w, http.StatusCreated, personJSON(fresh))
}

func firstFormFile(r *http.Request, field string) *multipart.FileHeader {
	if r.MultipartForm == nil || r.MultipartForm.File == nil {
		return nil
	}
	files := r.MultipartForm.File[field]
	if len(files) == 0 {
		return nil
	}
	return files[0]
}

// handlePersonPhotoView serves the person's current enrollment photo to
// an administrator. The bytes never leave sealed storage unopened, and
// the view is audited.
func (s *Server) handlePersonPhotoView(w http.ResponseWriter, r *http.Request, siteID, personID string, claims *UserClaims) {
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "ADMIN_ONLY", "Only an administrator can do this.", nil)
		return
	}
	person, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	if person.PhotoID == "" {
		s.writeError(w, http.StatusNotFound, "PHOTO_NOT_FOUND", "This person has no photo yet.", nil)
		return
	}
	vault, err := s.photoSeal()
	if err != nil {
		s.fail(w, http.StatusServiceUnavailable, "Photo storage is not configured.", err)
		return
	}
	sealed, mime, err := s.personRegistry.OpenPersonPhoto(r.Context(), siteID, personID, person.PhotoID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "PHOTO_NOT_FOUND", "No such photo.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the photo.", err)
		return
	}
	plain, err := vault.Open(sealed, personPhotoAAD(siteID, personID))
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The photo could not be opened.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_PHOTO_VIEWED", "person", map[string]interface{}{
		"person_id": personID, "business_id": person.BusinessID, "operator": claims.FullName,
	})
	w.Header().Set("Content-Type", mime)
	w.Header().Set("Cache-Control", "private, no-cache")
	_, _ = w.Write(plain)
}

// handleLinkViolation attributes one violation to the path's person by
// hand. Repeating the same link is a safe no-op; a violation already
// attributed to someone else is a conflict, never a silent steal — the
// operator unlinks first, so every identity change is deliberate.
func (s *Server) handleLinkViolation(w http.ResponseWriter, r *http.Request, siteID, personID, violationID string, claims *UserClaims) {
	var body struct {
		ClusterRef string `json:"cluster_ref"`
	}
	if r.ContentLength != 0 {
		if !s.decodePersonBody(w, r, &body) {
			return
		}
	}
	if body.ClusterRef != "" && !validPersonField(body.ClusterRef, maxClusterRefLen) {
		s.writeError(w, http.StatusBadRequest, "INVALID_CLUSTER_REF", "The cluster reference is not valid.", nil)
		return
	}
	person, violation, ok := s.findPersonAndViolation(w, r, siteID, personID, violationID)
	if !ok {
		return
	}
	if violation.PersonID == person.BusinessID {
		s.writeJSON(w, http.StatusOK, attributionJSON(violation))
		return
	}
	if violation.PersonID != "" {
		s.writeError(w, http.StatusConflict, "ALREADY_LINKED", "This violation is already attributed to another person; unlink it first.", nil)
		return
	}
	if err := s.personRegistry.SetViolationAttribution(r.Context(), siteID, violationID,
		person.BusinessID, ports.PersonMatchManual, nil); err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not link the violation.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_VIOLATION_LINKED", "person", map[string]interface{}{
		"person_id": personID, "business_id": person.BusinessID, "violation_id": violationID, "operator": claims.FullName,
	})
	if body.ClusterRef != "" {
		if _, err := s.personRegistry.AttributeDwellCluster(r.Context(), siteID, body.ClusterRef, person.BusinessID); err != nil {
			s.fail(w, http.StatusInternalServerError, "The violation was linked but the dwell history could not be attributed.", err)
			return
		}
	}
	violation.PersonID = person.BusinessID
	violation.MatchSource = ports.PersonMatchManual
	violation.MatchConfidence = nil
	s.writeJSON(w, http.StatusOK, attributionJSON(violation))
}

func (s *Server) handleUnlinkViolation(w http.ResponseWriter, r *http.Request, siteID, personID, violationID string, claims *UserClaims) {
	person, violation, ok := s.findPersonAndViolation(w, r, siteID, personID, violationID)
	if !ok {
		return
	}
	if violation.PersonID == "" {
		s.writeJSON(w, http.StatusOK, attributionJSON(violation))
		return
	}
	if violation.PersonID != person.BusinessID {
		s.writeError(w, http.StatusConflict, "LINKED_TO_OTHER", "This violation is attributed to a different person.", nil)
		return
	}
	if err := s.personRegistry.ClearViolationAttribution(r.Context(), siteID, violationID); err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not unlink the violation.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_VIOLATION_UNLINKED", "person", map[string]interface{}{
		"person_id": personID, "business_id": person.BusinessID, "violation_id": violationID, "operator": claims.FullName,
	})
	violation.PersonID = ""
	violation.MatchSource = ""
	violation.MatchConfidence = nil
	s.writeJSON(w, http.StatusOK, attributionJSON(violation))
}

func (s *Server) findPersonAndViolation(w http.ResponseWriter, r *http.Request, siteID, personID, violationID string) (ports.Person, ports.ViolationAttribution, bool) {
	person, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return person, ports.ViolationAttribution{}, false
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return person, ports.ViolationAttribution{}, false
	}
	violation, err := s.personRegistry.FindViolationAttribution(r.Context(), siteID, violationID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
		return person, violation, false
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the violation.", err)
		return person, violation, false
	}
	return person, violation, true
}

// personEdgeSiteScope enforces the per-site worker-token binding for the
// person ingestion endpoints. When the token presented is bound to one
// site (the security pass's EDGE_SITE_TOKEN_<site> support, recorded in
// the request context by workerAuthMiddleware), ingestion naming any
// other site is refused. With the global token nothing is bound and
// every site is allowed, exactly like the other edge endpoints.
func personEdgeSiteScope(w http.ResponseWriter, r *http.Request, siteID string) bool {
	bound, _ := r.Context().Value("worker_site_id").(string)
	if bound == "" {
		return true
	}
	parsed, err := uuid.Parse(siteID)
	if err != nil || parsed.String() != bound {
		http.Error(w, `{"error":"forbidden: worker token is scoped to another site"}`, http.StatusForbidden)
		return false
	}
	return true
}

// handleEdgeViolationAttribution receives one face-match attribution
// from the edge matcher (worker-token auth): the violation, the enrolled
// person it matched, and the match confidence. The first attribution
// wins: an existing attribution — automatic or manual — is never
// overwritten by a later automatic report, so identity corrections stay
// operator actions. Re-reporting the same person only refreshes the
// confidence. An unenrolled person id is refused: the edge can only
// attribute to the registry it was provisioned with.
func (s *Server) handleEdgeViolationAttribution(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personRegistry == nil {
		http.Error(w, `{"error":"person attribution unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		SiteID      string   `json:"site_id"`
		ViolationID string   `json:"violation_id"`
		PersonID    string   `json:"person_id"`
		Confidence  *float64 `json:"confidence"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !validAttributionRequest(req.SiteID, req.ViolationID, req.PersonID, req.Confidence) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, req.SiteID) {
		return
	}
	person, err := s.personRegistry.FindRegistryPersonByBusinessID(r.Context(), req.SiteID, req.PersonID)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"person not found"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	current, err := s.personRegistry.FindViolationAttribution(r.Context(), req.SiteID, req.ViolationID)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"violation not found"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if current.PersonID != "" && current.PersonID != person.BusinessID {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"attributed": false, "reason": "already_attributed"})
		return
	}
	if err := s.personRegistry.SetViolationAttribution(r.Context(), req.SiteID, req.ViolationID,
		person.BusinessID, ports.PersonMatchAuto, req.Confidence); err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"attributed": true})
}

func validAttributionRequest(siteID, violationID, personID string, confidence *float64) bool {
	if _, err := uuid.Parse(siteID); err != nil {
		return false
	}
	if _, err := uuid.Parse(violationID); err != nil {
		return false
	}
	if !validPersonField(personID, maxBusinessIDLen) {
		return false
	}
	return confidence != nil && !math.IsNaN(*confidence) && !math.IsInf(*confidence, 0) &&
		*confidence >= 0 && *confidence <= 1
}

// handleEdgeDwellEpisode receives one completed dwell episode from a
// dwell door's tripwire machine (worker-token auth): the entry/exit pair,
// the identified person when known, else the anonymous cluster. The
// worker supplies the episode id, so a retry after a lost answer stores
// nothing twice. Duration is computed by the store from the timestamps.
func (s *Server) handleEdgeDwellEpisode(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personRegistry == nil {
		http.Error(w, `{"error":"dwell ingestion unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		ID            string    `json:"id"`
		SiteID        string    `json:"site_id"`
		DoorID        string    `json:"door_id"`
		PersonID      string    `json:"person_id"`
		ClusterRef    string    `json:"cluster_ref"`
		EnteredAt     time.Time `json:"entered_at"`
		ExitedAt      time.Time `json:"exited_at"`
		OverThreshold bool      `json:"over_threshold"`
		// Role-rule verdict (slice 6); absent on legacy workers.
		LimitSec     *float64 `json:"limit_sec"`
		OverLimit    *bool    `json:"over_limit"`
		RoleID       string   `json:"role_id"`
		RoleName     string   `json:"role_name"`
		RuleCode     string   `json:"rule_code"`
		RulesVersion string   `json:"rules_version"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !validDwellEpisode(req.ID, req.SiteID, req.DoorID, req.PersonID, req.ClusterRef, req.EnteredAt, req.ExitedAt) ||
		!validDwellVerdict(req.LimitSec, req.RoleID, req.RoleName, req.RuleCode, req.RulesVersion) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	// Legacy workers send no verdict: over_limit then mirrors the
	// door threshold, exactly the pre-slice-6 meaning.
	overLimit := req.OverThreshold
	if req.OverLimit != nil {
		overLimit = *req.OverLimit
	}
	if !personEdgeSiteScope(w, r, req.SiteID) {
		return
	}
	err := s.personRegistry.RecordDwellEpisode(r.Context(), req.SiteID, ports.DwellEpisode{
		ID: req.ID, SiteID: req.SiteID, DoorID: req.DoorID, PersonID: req.PersonID,
		ClusterRef: req.ClusterRef, EnteredAt: req.EnteredAt, ExitedAt: req.ExitedAt,
		OverThreshold: req.OverThreshold,
		LimitSec:      req.LimitSec, OverLimit: overLimit,
		RoleID: req.RoleID, RoleName: req.RoleName,
		RuleCode: req.RuleCode, RulesVersion: req.RulesVersion,
	})
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"site or person not found"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": true})
}

func validDwellEpisode(id, siteID, doorID, personID, clusterRef string, enteredAt, exitedAt time.Time) bool {
	if _, err := uuid.Parse(id); err != nil {
		return false
	}
	if _, err := uuid.Parse(siteID); err != nil {
		return false
	}
	if !validPersonField(doorID, maxDoorIDLen) {
		return false
	}
	if personID != "" && !validPersonField(personID, maxBusinessIDLen) {
		return false
	}
	if clusterRef != "" && !validPersonField(clusterRef, maxClusterRefLen) {
		return false
	}
	if personID == "" && clusterRef == "" {
		return false
	}
	if enteredAt.IsZero() || exitedAt.IsZero() || exitedAt.Before(enteredAt) {
		return false
	}
	return exitedAt.Sub(enteredAt) <= maxDwellEpisode
}

// validDwellVerdict bounds the slice-6 role verdict fields. All are
// optional (legacy workers omit them); when present they must be
// sane — a verdict naming a rule other than dwell_over_limit, or a
// negative limit, is refused rather than stored.
func validDwellVerdict(limitSec *float64, roleID, roleName, ruleCode, rulesVersion string) bool {
	if limitSec != nil && (*limitSec < 0 || *limitSec > 24*3600) {
		return false
	}
	if roleID != "" {
		if _, err := uuid.Parse(roleID); err != nil {
			return false
		}
	}
	if ruleCode != "" && ruleCode != ports.RuleDwellOverLimit {
		return false
	}
	return (roleName == "" || validPersonField(roleName, 100)) && len(rulesVersion) <= 200 && !hasControlChars(rulesVersion)
}
