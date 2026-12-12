package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Unknown-person alerts and visits (migration 00040, spec
// ROLE_BASED_RULES §2.5). An unknown person is never accused: the edge
// raises an alert with photo and video, and the operator resolves it by
// enrolling the person, marking a visit, or dismissing with a reason.
// Resolution never creates retroactive violations.

func unknownAlertJSON(a ports.UnknownAlert) map[string]interface{} {
	var zoneID, resolvedPerson, resolvedVisit, dismissReason, resolvedBy, resolvedAt interface{}
	if a.ZoneID != "" {
		zoneID = a.ZoneID
	}
	if a.ResolvedPersonID != "" {
		resolvedPerson = a.ResolvedPersonID
	}
	if a.ResolvedVisitID != "" {
		resolvedVisit = a.ResolvedVisitID
	}
	if a.DismissReason != "" {
		dismissReason = a.DismissReason
	}
	if a.ResolvedBy != "" {
		resolvedBy = a.ResolvedBy
	}
	if a.ResolvedAt != nil {
		resolvedAt = a.ResolvedAt.UTC().Format(time.RFC3339)
	}
	return map[string]interface{}{
		"id":                 a.ID,
		"site_id":            a.SiteID,
		"episode_key":        a.EpisodeKey,
		"zone_id":            zoneID,
		"zone_name":          a.ZoneName,
		"zone_type":          a.ZoneType,
		"camera_id":          a.CameraID,
		"camera_name":        a.CameraName,
		"severity":           a.Severity,
		"identity_status":    a.IdentityStatus,
		"ppe_observations":   a.PPEObservations,
		"snapshot_path":      a.SnapshotPath,
		"clip_path":          a.ClipPath,
		"has_embedding":      a.HasEmbedding,
		"first_seen_at":      a.FirstSeenAt.UTC().Format(time.RFC3339),
		"last_seen_at":       a.LastSeenAt.UTC().Format(time.RFC3339),
		"sighting_count":     a.SightingCount,
		"status":             a.Status,
		"resolved_person_id": resolvedPerson,
		"resolved_visit_id":  resolvedVisit,
		"dismiss_reason":     dismissReason,
		"resolved_by":        resolvedBy,
		"resolved_at":        resolvedAt,
		"rules_version":      a.RulesVersion,
		"created_at":         a.CreatedAt.UTC().Format(time.RFC3339),
		"updated_at":         a.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func visitJSON(v ports.Visit) map[string]interface{} {
	var hostPerson, originAlert interface{}
	if v.HostPersonID != "" {
		hostPerson = v.HostPersonID
	}
	if v.OriginAlertID != "" {
		originAlert = v.OriginAlertID
	}
	allowed := v.AllowedZoneIDs
	if allowed == nil {
		allowed = []string{}
	}
	return map[string]interface{}{
		"id":               v.ID,
		"site_id":          v.SiteID,
		"visitor_name":     v.VisitorName,
		"host_person_id":   hostPerson,
		"host_name":        v.HostName,
		"purpose":          v.Purpose,
		"valid_from":       v.ValidFrom.UTC().Format(time.RFC3339),
		"valid_until":      v.ValidUntil.UTC().Format(time.RFC3339),
		"allowed_zone_ids": allowed,
		"status":           v.Status,
		"has_embedding":    v.HasEmbedding,
		"origin_alert_id":  originAlert,
		"created_by":       v.CreatedBy,
		"created_at":       v.CreatedAt.UTC().Format(time.RFC3339),
		"updated_at":       v.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

// handleSiteUnknownAlerts routes /api/v1/sites/{site}/unknown-alerts...
func (s *Server) handleSiteUnknownAlerts(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims, ok := s.rolesGuard(w, r)
	if !ok {
		return
	}
	rest := parts[5:]
	switch {
	case len(rest) == 0:
		if r.Method != http.MethodGet {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
			return
		}
		s.handleListUnknownAlerts(w, r, siteID)
	case len(rest) == 1:
		alertID := rest[0]
		if _, err := uuid.Parse(alertID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The alert id is not valid.", nil)
			return
		}
		if r.Method != http.MethodGet {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
			return
		}
		alert, err := s.personRoles.FindUnknownAlert(r.Context(), siteID, alertID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "alert not found", nil)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not read the alert.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, unknownAlertJSON(alert))
	case len(rest) == 2 && (rest[1] == "snapshot" || rest[1] == "clip"):
		alertID := rest[0]
		if _, err := uuid.Parse(alertID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The alert id is not valid.", nil)
			return
		}
		s.handleUnknownAlertEvidence(w, r, siteID, alertID, rest[1] == "clip", claims)
	case len(rest) == 2 && (rest[1] == "enroll" || rest[1] == "visit" || rest[1] == "dismiss"):
		alertID := rest[0]
		if _, err := uuid.Parse(alertID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The alert id is not valid.", nil)
			return
		}
		if r.Method != http.MethodPost {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
			return
		}
		switch rest[1] {
		case "enroll":
			s.handleEnrollFromAlert(w, r, siteID, alertID, claims)
		case "visit":
			s.handleMarkAlertVisit(w, r, siteID, alertID, claims)
		case "dismiss":
			s.handleDismissAlert(w, r, siteID, alertID, claims)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown unknown-alerts resource", nil)
	}
}

// handleUnknownAlertEvidence serves the alert's stored snapshot or clip
// (GET .../unknown-alerts/{id}/snapshot|clip), the same convention as
// violation evidence: site-scoped by the route, only the persisted path
// is served, and an explicit download is audited. The clip path is the
// one stored on the alert, not derived from the snapshot name.
func (s *Server) handleUnknownAlertEvidence(w http.ResponseWriter, r *http.Request, siteID, alertID string, clip bool, claims *UserClaims) {
	if r.Method != http.MethodGet && !(clip && r.Method == http.MethodHead) {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	alert, err := s.personRoles.FindUnknownAlert(r.Context(), siteID, alertID)
	if errors.Is(err, ports.ErrNotFound) {
		http.NotFound(w, r)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the alert.", err)
		return
	}
	path := alert.SnapshotPath
	kind := "snapshot"
	if clip {
		path = alert.ClipPath
		kind = "clip"
	}
	s.serveStoredEvidence(w, r, siteID, path, clip, "unknown-alert-"+safeFileToken(alertID)+"-"+kind, func() {
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "UNKNOWN_ALERT_EVIDENCE_DOWNLOAD", "unknown_alerts", map[string]interface{}{
			"alert_id": alertID, "kind": kind, "operator": claims.FullName,
		})
	})
}

func (s *Server) handleListUnknownAlerts(w http.ResponseWriter, r *http.Request, siteID string) {
	q := r.URL.Query()
	filter := ports.UnknownAlertFilter{
		Status: q.Get("status"), Severity: q.Get("severity"),
		IdentityStatus: q.Get("identity_status"),
	}
	switch filter.Status {
	case "", ports.AlertPending, ports.AlertEnrolled, ports.AlertVisit,
		ports.AlertDismissed, ports.AlertAutoCancelled:
	default:
		s.writeError(w, http.StatusBadRequest, "INVALID_FILTER", "Unknown status filter.", nil)
		return
	}
	switch filter.Severity {
	case "", ports.AlertSeverityRoutine, ports.AlertSeverityElevated, ports.AlertSeverityCritical:
	default:
		s.writeError(w, http.StatusBadRequest, "INVALID_FILTER", "Unknown severity filter.", nil)
		return
	}
	switch filter.IdentityStatus {
	case "", ports.IdentityNotEnrolled, ports.IdentityNotIdentifiable:
	default:
		s.writeError(w, http.StatusBadRequest, "INVALID_FILTER", "Unknown identity_status filter.", nil)
		return
	}
	if v := q.Get("limit"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 500 {
			s.writeError(w, http.StatusBadRequest, "INVALID_FILTER", "limit must be between 1 and 500.", nil)
			return
		}
		filter.Limit = n
	}
	alerts, err := s.personRoles.ListUnknownAlerts(r.Context(), siteID, filter)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the unknown alerts.", err)
		return
	}
	out := make([]interface{}, 0, len(alerts))
	for _, a := range alerts {
		out = append(out, unknownAlertJSON(a))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"alerts": out})
}

// writeAlertResolveError maps a resolution failure: already-resolved is
// a 409 carrying the current status, so a second operator sees what
// happened instead of a bare conflict.
func (s *Server) writeAlertResolveError(w http.ResponseWriter, err error, public string) {
	var resolved *ports.AlertResolvedError
	if errors.As(err, &resolved) {
		s.writeError(w, http.StatusConflict, "ALREADY_RESOLVED",
			"This alert was already resolved.",
			map[string]interface{}{"status": resolved.Status})
		return
	}
	if errors.Is(err, ports.ErrPersonExists) {
		s.writeError(w, http.StatusConflict, "PERSON_EXISTS", "This business id is already enrolled in this site.", nil)
		return
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "alert, role or host not found in this site", nil)
		return
	}
	s.fail(w, http.StatusInternalServerError, public, err)
}

func (s *Server) handleEnrollFromAlert(w http.ResponseWriter, r *http.Request, siteID, alertID string, claims *UserClaims) {
	var body struct {
		BusinessID    string     `json:"business_id"`
		FullName      string     `json:"full_name"`
		FaceEmbedding *[]float64 `json:"face_embedding"`
		RoleID        string     `json:"role_id"`
	}
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	businessID := strings.TrimSpace(body.BusinessID)
	fullName := strings.TrimSpace(body.FullName)
	if !validPersonField(businessID, maxBusinessIDLen) {
		s.writeError(w, http.StatusBadRequest, "INVALID_BUSINESS_ID", "A business id of at most 100 characters is required.", nil)
		return
	}
	if !validPersonField(fullName, maxFullNameLen) {
		s.writeError(w, http.StatusBadRequest, "INVALID_FULL_NAME", "A full name of at most 200 characters is required.", nil)
		return
	}
	if body.RoleID != "" {
		if _, err := uuid.Parse(body.RoleID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ROLE_ID", "The role id is not valid.", nil)
			return
		}
	}
	embeddingEnc := ""
	if body.FaceEmbedding != nil {
		sealed, err := sealFaceEmbedding(*body.FaceEmbedding)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_EMBEDDING", "The face embedding is not valid.", nil)
			return
		}
		embeddingEnc = sealed
	}
	person, alert, err := s.personRoles.ResolveUnknownAlertEnroll(r.Context(), siteID, alertID,
		ports.Person{BusinessID: businessID, FullName: fullName,
			EnrolledBy: claims.UserID, RoleID: body.RoleID},
		embeddingEnc, claims.UserID)
	if err != nil {
		s.writeAlertResolveError(w, err, "Could not enroll from the alert.")
		return
	}
	// The alert snapshot becomes the enrollment photo when it is usable,
	// mirroring enroll-from-violation. The enrollment stands either way;
	// a photo failure is surfaced, not hidden.
	photoStored := false
	if alert.SnapshotPath != "" {
		if raw, ok := s.readSiteEvidenceBytes(siteID, alert.SnapshotPath); ok {
			if photo, reason := sanitizePhoto(raw); reason == "" {
				if err := s.storePersonPhoto(r, siteID, person, photo, claims.UserID); err != nil {
					s.fail(w, http.StatusInternalServerError, "The person was enrolled but the alert snapshot could not be stored as their photo.", err)
					return
				}
				photoStored = true
			}
		}
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_ENROLLED", "person", map[string]interface{}{
		"person_id": person.ID, "business_id": person.BusinessID, "operator": claims.FullName,
		"role_id": person.RoleID, "role_name": person.RoleName, "source": "unknown_alert",
	})
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "UNKNOWN_ALERT_ENROLLED", "unknown_alert", map[string]interface{}{
		"alert_id": alertID, "person_id": person.ID, "business_id": person.BusinessID,
		"photo_stored": photoStored, "operator": claims.FullName,
	})
	if fresh, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, person.ID); err == nil {
		person = fresh
	}
	s.writeJSON(w, http.StatusCreated, map[string]interface{}{
		"person": personJSON(person), "alert": unknownAlertJSON(alert),
	})
}

type visitBody struct {
	VisitorName    string     `json:"visitor_name"`
	HostPersonID   string     `json:"host_person_id"`
	HostName       string     `json:"host_name"`
	Purpose        string     `json:"purpose"`
	ValidFrom      *time.Time `json:"valid_from"`
	ValidUntil     *time.Time `json:"valid_until"`
	AllowedZoneIDs []string   `json:"allowed_zone_ids"`
	FaceEmbedding  *[]float64 `json:"face_embedding"`
}

// toVisit validates one visit payload. The default window is now until
// the end of the current day (UTC here; the operator can send explicit
// bounds) — a visit never silently runs overnight.
func (b *visitBody) toVisit(createdBy string) (ports.Visit, string) {
	now := time.Now().UTC()
	visit := ports.Visit{
		VisitorName: strings.TrimSpace(b.VisitorName),
		HostName:    strings.TrimSpace(b.HostName),
		Purpose:     strings.TrimSpace(b.Purpose),
		ValidFrom:   now,
		ValidUntil:  time.Date(now.Year(), now.Month(), now.Day(), 23, 59, 59, 0, time.UTC),
		CreatedBy:   createdBy,
	}
	if b.ValidFrom != nil {
		visit.ValidFrom = b.ValidFrom.UTC()
	}
	if b.ValidUntil != nil {
		visit.ValidUntil = b.ValidUntil.UTC()
	}
	if visit.VisitorName != "" && !validPersonField(visit.VisitorName, maxFullNameLen) {
		return visit, "The visitor name is not valid."
	}
	if visit.HostName != "" && !validPersonField(visit.HostName, maxFullNameLen) {
		return visit, "The host name is not valid."
	}
	if len([]rune(visit.Purpose)) > 500 || hasControlChars(visit.Purpose) {
		return visit, "The purpose is too long."
	}
	if b.HostPersonID != "" {
		if _, err := uuid.Parse(b.HostPersonID); err != nil {
			return visit, "The host person id is not valid."
		}
		visit.HostPersonID = b.HostPersonID
	}
	if !visit.ValidUntil.After(visit.ValidFrom) {
		return visit, "valid_until must be after valid_from."
	}
	if visit.ValidUntil.Sub(visit.ValidFrom) > 31*24*time.Hour {
		return visit, "A visit window may not exceed 31 days."
	}
	if b.AllowedZoneIDs != nil {
		if len(b.AllowedZoneIDs) > 256 {
			return visit, "Too many allowed zones."
		}
		for _, zoneID := range b.AllowedZoneIDs {
			if zoneID == "" || len(zoneID) > 100 || hasControlChars(zoneID) {
				return visit, "An allowed zone id is not valid."
			}
		}
		visit.AllowedZoneIDs = b.AllowedZoneIDs
	}
	return visit, ""
}

func (s *Server) handleMarkAlertVisit(w http.ResponseWriter, r *http.Request, siteID, alertID string, claims *UserClaims) {
	settings, err := s.personRoles.RoleSettings(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the role settings.", err)
		return
	}
	if settings.VisitorRoleID == "" {
		s.writeError(w, http.StatusConflict, "NO_VISITOR_ROLE",
			"No visitor role is designated for this site; designate one in role settings first.", nil)
		return
	}
	var body visitBody
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	visit, msg := body.toVisit(claims.UserID)
	if msg != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_VISIT", msg, nil)
		return
	}
	stored, alert, err := s.personRoles.ResolveUnknownAlertVisit(r.Context(), siteID, alertID, visit, claims.UserID)
	if err != nil {
		s.writeAlertResolveError(w, err, "Could not mark the visit.")
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "UNKNOWN_ALERT_MARKED_VISIT", "unknown_alert", map[string]interface{}{
		"alert_id": alertID, "visit_id": stored.ID, "visitor_name": stored.VisitorName,
		"valid_until": stored.ValidUntil.UTC().Format(time.RFC3339), "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusCreated, map[string]interface{}{
		"visit": visitJSON(stored), "alert": unknownAlertJSON(alert),
	})
}

func (s *Server) handleDismissAlert(w http.ResponseWriter, r *http.Request, siteID, alertID string, claims *UserClaims) {
	var body struct {
		Reason string `json:"reason"`
	}
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	reason := strings.TrimSpace(body.Reason)
	if !validPersonField(reason, 500) {
		s.writeError(w, http.StatusBadRequest, "INVALID_REASON", "A dismissal reason is required.", nil)
		return
	}
	alert, err := s.personRoles.DismissUnknownAlert(r.Context(), siteID, alertID, reason, claims.UserID)
	if err != nil {
		s.writeAlertResolveError(w, err, "Could not dismiss the alert.")
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "UNKNOWN_ALERT_DISMISSED", "unknown_alert", map[string]interface{}{
		"alert_id": alertID, "reason": reason, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, unknownAlertJSON(alert))
}

// handleSiteVisits routes /api/v1/sites/{site}/visits...
func (s *Server) handleSiteVisits(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims, ok := s.rolesGuard(w, r)
	if !ok {
		return
	}
	rest := parts[5:]
	switch {
	case len(rest) == 0:
		switch r.Method {
		case http.MethodGet:
			visits, err := s.personRoles.ListVisits(r.Context(), siteID)
			if err != nil {
				s.fail(w, http.StatusInternalServerError, "Could not read the visits.", err)
				return
			}
			out := make([]interface{}, 0, len(visits))
			for _, v := range visits {
				out = append(out, visitJSON(v))
			}
			s.writeJSON(w, http.StatusOK, map[string]interface{}{"visits": out})
		case http.MethodPost:
			s.handleCreateVisit(w, r, siteID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		}
	case len(rest) == 2 && rest[1] == "end":
		visitID := rest[0]
		if _, err := uuid.Parse(visitID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The visit id is not valid.", nil)
			return
		}
		if r.Method != http.MethodPost {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
			return
		}
		visit, err := s.personRoles.EndVisit(r.Context(), siteID, visitID)
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "visit not found", nil)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not end the visit.", err)
			return
		}
		s.LogAuditAction(r.Context(), siteID, claims.UserID, "VISIT_ENDED", "visit", map[string]interface{}{
			"visit_id": visit.ID, "visitor_name": visit.VisitorName, "operator": claims.FullName,
		})
		s.writeJSON(w, http.StatusOK, visitJSON(visit))
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown visits resource", nil)
	}
}

func (s *Server) handleCreateVisit(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims) {
	var body visitBody
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	visit, msg := body.toVisit(claims.UserID)
	if msg != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_VISIT", msg, nil)
		return
	}
	embeddingEnc := ""
	if body.FaceEmbedding != nil {
		sealed, err := sealFaceEmbedding(*body.FaceEmbedding)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_EMBEDDING", "The face embedding is not valid.", nil)
			return
		}
		embeddingEnc = sealed
	}
	stored, err := s.personRoles.CreateVisit(r.Context(), siteID, visit, embeddingEnc)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site or host not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not create the visit.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "VISIT_CREATED", "visit", map[string]interface{}{
		"visit_id": stored.ID, "visitor_name": stored.VisitorName,
		"valid_until":   stored.ValidUntil.UTC().Format(time.RFC3339),
		"has_embedding": stored.HasEmbedding, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusCreated, visitJSON(stored))
}

// --- Edge ingestion -------------------------------------------------

type edgeUnknownAlertBody struct {
	SiteID          string                 `json:"site_id"`
	EpisodeKey      string                 `json:"episode_key"`
	ZoneID          string                 `json:"zone_id"`
	ZoneName        string                 `json:"zone_name"`
	ZoneType        string                 `json:"zone_type"`
	CameraID        string                 `json:"camera_id"`
	CameraName      string                 `json:"camera_name"`
	Severity        string                 `json:"severity"`
	IdentityStatus  string                 `json:"identity_status"`
	PPEObservations map[string]interface{} `json:"ppe_observations"`
	SnapshotPath    string                 `json:"snapshot_path"`
	ClipPath        string                 `json:"clip_path"`
	FaceEmbedding   *[]float64             `json:"face_embedding"`
	FirstSeenAt     time.Time              `json:"first_seen_at"`
	LastSeenAt      time.Time              `json:"last_seen_at"`
	SightingCount   int                    `json:"sighting_count"`
	RulesVersion    string                 `json:"rules_version"`
	// IdentifiedLater cancels the pending alert for this episode instead
	// of upserting: the edge recognised the person after alerting.
	IdentifiedLater bool `json:"identified_later"`
}

func validEvidenceRelPath(p string) bool {
	return p == "" || (!strings.HasPrefix(p, "/") && !strings.Contains(p, "..") &&
		!strings.Contains(p, "\\") && len(p) <= 512 && !hasControlChars(p))
}

// handleEdgeUnknownAlert ingests one unknown episode from the edge,
// idempotent by episode key. The worker computes the face embedding
// (the backend has no face model); it is sealed here and never served
// to operators.
func (s *Server) handleEdgeUnknownAlert(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personRoles == nil {
		http.Error(w, `{"error":"person roles unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var body edgeUnknownAlertBody
	dec := json.NewDecoder(io.LimitReader(r.Body, 256<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(body.SiteID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, body.SiteID) {
		return
	}
	if body.EpisodeKey == "" || len(body.EpisodeKey) > 200 || hasControlChars(body.EpisodeKey) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if body.IdentifiedLater {
		cancelled, err := s.personRoles.AutoCancelUnknownAlert(r.Context(), body.SiteID, body.EpisodeKey)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"auto_cancelled": cancelled})
		return
	}
	switch body.Severity {
	case ports.AlertSeverityRoutine, ports.AlertSeverityElevated, ports.AlertSeverityCritical:
	default:
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	switch body.IdentityStatus {
	case ports.IdentityNotEnrolled, ports.IdentityNotIdentifiable:
	default:
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if body.ZoneType != "" && !ports.ValidRoleZoneType(body.ZoneType) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if len(body.ZoneID) > 100 || len(body.ZoneName) > 200 || len(body.CameraID) > 100 ||
		len(body.CameraName) > 200 || len(body.RulesVersion) > 128 ||
		hasControlChars(body.ZoneID) || hasControlChars(body.ZoneName) ||
		hasControlChars(body.CameraID) || hasControlChars(body.CameraName) ||
		!validEvidenceRelPath(body.SnapshotPath) || !validEvidenceRelPath(body.ClipPath) ||
		body.FirstSeenAt.IsZero() || body.LastSeenAt.IsZero() ||
		body.LastSeenAt.Before(body.FirstSeenAt) || body.SightingCount < 1 {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	embeddingEnc := ""
	if body.FaceEmbedding != nil {
		sealed, err := sealFaceEmbedding(*body.FaceEmbedding)
		if err != nil {
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		embeddingEnc = sealed
	}
	alert := ports.UnknownAlert{
		EpisodeKey: body.EpisodeKey, ZoneID: body.ZoneID, ZoneName: body.ZoneName,
		ZoneType: body.ZoneType, CameraID: body.CameraID, CameraName: body.CameraName,
		Severity: body.Severity, IdentityStatus: body.IdentityStatus,
		PPEObservations: body.PPEObservations, SnapshotPath: body.SnapshotPath,
		ClipPath: body.ClipPath, EmbeddingEnc: embeddingEnc,
		FirstSeenAt: body.FirstSeenAt, LastSeenAt: body.LastSeenAt,
		SightingCount: body.SightingCount, RulesVersion: body.RulesVersion,
	}
	if alert.PPEObservations == nil {
		alert.PPEObservations = map[string]interface{}{}
	}
	stored, created, err := s.personRoles.UpsertUnknownAlert(r.Context(), body.SiteID, alert)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"site not found"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	s.writeJSON(w, status, map[string]interface{}{
		"id": stored.ID, "status": stored.Status, "created": created,
	})
}

type edgeShadowBody struct {
	SiteID   string     `json:"site_id"`
	At       *time.Time `json:"at"`
	Counters []struct {
		Outcome        string `json:"outcome"`
		RuleCode       string `json:"rule_code"`
		RoleName       string `json:"role_name"`
		IdentityStatus string `json:"identity_status"`
		Severity       string `json:"severity"`
		Count          int64  `json:"count"`
	} `json:"counters"`
}

// handleEdgeRoleShadow records aggregate shadow-mode counters. Counts
// only: no snapshots, no person references ever cross this endpoint.
func (s *Server) handleEdgeRoleShadow(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personRoles == nil {
		http.Error(w, `{"error":"person roles unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var body edgeShadowBody
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(body.SiteID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, body.SiteID) {
		return
	}
	if len(body.Counters) == 0 || len(body.Counters) > 256 {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	counters := make([]ports.ShadowCounter, 0, len(body.Counters))
	for _, c := range body.Counters {
		switch c.Outcome {
		case "would_violate", "suppressed", "unknown_alert":
		default:
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		switch c.RuleCode {
		case "", ports.RuleZoneAccessDenied, ports.RulePPEMaskMissing,
			ports.RulePPEHairnetMissing, ports.RuleDwellOverLimit:
		default:
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		switch c.Severity {
		case "", ports.AlertSeverityRoutine, ports.AlertSeverityElevated, ports.AlertSeverityCritical:
		default:
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		switch c.IdentityStatus {
		case "", ports.IdentityIdentified, ports.IdentityNotEnrolled, ports.IdentityNotIdentifiable:
		default:
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		if len(c.RoleName) > 100 || hasControlChars(c.RoleName) || c.Count < 1 || c.Count > 1_000_000 {
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		counters = append(counters, ports.ShadowCounter{
			Outcome: c.Outcome, RuleCode: c.RuleCode, RoleName: c.RoleName,
			IdentityStatus: c.IdentityStatus, Severity: c.Severity, Count: c.Count,
		})
	}
	at := time.Now().UTC()
	if body.At != nil {
		at = body.At.UTC()
	}
	if err := s.personRoles.RecordShadowCounters(r.Context(), body.SiteID, at, counters); err != nil {
		if errors.Is(err, ports.ErrNotFound) {
			http.Error(w, `{"error":"site not found"}`, http.StatusNotFound)
			return
		}
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"recorded": len(counters)})
}

// StartVisitExpirySweeper expires visits whose window has passed and
// deletes their temporary embeddings, once per interval. A visitor
// biometric never outlives its window even if no operator ends it.
func (s *Server) StartVisitExpirySweeper(ctx context.Context, every time.Duration) {
	if s.personRoles == nil {
		return
	}
	go func() {
		t := time.NewTicker(every)
		defer t.Stop()
		for {
			s.SweepVisitExpiry(ctx)
			select {
			case <-ctx.Done():
				return
			case <-t.C:
			}
		}
	}()
}

// SweepVisitExpiry runs one expiry pass over every active site and
// returns how many visits expired.
func (s *Server) SweepVisitExpiry(ctx context.Context) int {
	total := 0
	for _, siteID := range s.getActiveSiteIDs(ctx) {
		expired, err := s.personRoles.ExpireVisits(ctx, siteID, time.Now().UTC())
		if err != nil {
			log.Printf("[Visits] site=%s expiry failed: %v", siteID, err)
			continue
		}
		for _, visit := range expired {
			total++
			s.LogAuditAction(ctx, siteID, "visit-expiry-sweeper", "VISIT_EXPIRED", "visit", map[string]interface{}{
				"visit_id": visit.ID, "visitor_name": visit.VisitorName,
			})
		}
	}
	return total
}
