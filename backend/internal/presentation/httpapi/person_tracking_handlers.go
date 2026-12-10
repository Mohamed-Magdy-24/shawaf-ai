package httpapi

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Designated-person tracking: the backend middle of the loop (spec:
// PERSON_IDENTITY_AND_REPORTS, designated-person tracking).
//
// Operators issue designations here — nested under the registry
// person for an enrolled identity, and under the site's
// person-tracking resource for an anonymous appearance cluster. The
// store keeps them durably (migration 00039); the site's edge
// coordinator picks the live one up over the worker channel
// (handleEdgeTrackDesignations) and posts the identity's sightings
// back (handleEdgeTrackSighting); the operator's track view reads
// the session — current camera plus trail — from the same records.
//
// Bounds from migration 00039 and the cameras table, enforced at the
// door like the registry handlers enforce theirs.
const (
	maxGlobalIDLen = 200 // person_track_designations.global_id VARCHAR(200)
	maxCameraIDLen = 100 // cameras.camera_id VARCHAR(100)

	// The spec's time box: a designation runs for a bounded time and
	// stops on its own. Thirty minutes is the product default when
	// the operator does not name one; a request may name 1 minute to
	// 4 hours.
	defaultTrackTTL = 30 * time.Minute
	minTrackTTL     = time.Minute
	maxTrackTTL     = 4 * time.Hour

	// A session's trail read is capped: the trail is a live view of
	// where the person has been during one designation, and a longer
	// history belongs to reports, not this endpoint.
	maxTrackSightings = 500
)

// trackTTL resolves a request's optional ttl_sec against the bounds.
func trackTTL(ttlSec *float64) (time.Duration, bool) {
	if ttlSec == nil {
		return defaultTrackTTL, true
	}
	if math.IsNaN(*ttlSec) || math.IsInf(*ttlSec, 0) {
		return 0, false
	}
	ttl := time.Duration(*ttlSec * float64(time.Second))
	return ttl, ttl >= minTrackTTL && ttl <= maxTrackTTL
}

// trackSessionJSON renders one target's tracking session in the
// shape the mobile track view parses (TrackSession.fromJson): the
// designation's state, the current camera, and the trail of camera
// segments built from the stored sightings. live_feed is false: no
// push channel serves this view — positions are the latest the edge
// posted, read fresh on every call, and the UI says exactly that.
//
// A target that was never designated renders as not-tracking; any
// other store failure is returned as an error so the caller answers
// 500 instead of dressing a failure up as an empty session.
func (s *Server) trackSessionJSON(r *http.Request, siteID, personID, globalID string) (map[string]interface{}, error) {
	out := map[string]interface{}{
		"person_id":  personID,
		"status":     "not_tracking",
		"started_at": nil,
		"expires_at": nil,
		"current":    nil,
		"trail":      []interface{}{},
		"zoom_mode":  "none",
		"live_feed":  false,
	}
	if globalID != "" {
		out["global_id"] = globalID
	}
	if s.personTracking == nil {
		return out, nil
	}
	des, err := s.personTracking.LatestTrackDesignation(r.Context(), siteID, personID, globalID)
	if errors.Is(err, ports.ErrNotFound) {
		return out, nil
	}
	if err != nil {
		return nil, err
	}
	now := time.Now()
	status := "active"
	var sessionEnd *time.Time
	switch {
	case des.EndedAt != nil:
		status = "ended"
		sessionEnd = des.EndedAt
	case des.ExpiresAt != nil && !now.Before(*des.ExpiresAt):
		status = "ended"
		sessionEnd = des.ExpiresAt
	}
	out["status"] = status
	out["started_at"] = des.DesignatedAt.UTC().Format(time.RFC3339)
	if des.ExpiresAt != nil {
		out["expires_at"] = des.ExpiresAt.UTC().Format(time.RFC3339)
	}
	sightings, err := s.personTracking.ListTrackSightings(r.Context(), siteID, des.ID, maxTrackSightings)
	if err != nil {
		return nil, err
	}
	trail, current, zoom := buildTrackTrail(sightings, status == "active", sessionEnd)
	out["trail"] = trail
	out["current"] = current
	out["zoom_mode"] = zoom
	return out, nil
}

// writeTrackSession answers with the target's session JSON, mapping
// a store failure onto a 500 instead of an empty session.
func (s *Server) writeTrackSession(w http.ResponseWriter, r *http.Request, status int, siteID, personID, globalID string) {
	session, err := s.trackSessionJSON(r, siteID, personID, globalID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the tracking session.", err)
		return
	}
	s.writeJSON(w, status, session)
}

// buildTrackTrail folds a designation's sightings (oldest first)
// into camera segments: consecutive sightings on one camera are one
// stay, entered at the first sighting and exited when the person
// shows up on another camera. The final segment stays open while the
// session is active (it is the current position); on an ended session
// it closes at the moment tracking ended. Zoom follows the latest
// sighting's camera capability — "ptz" only when that camera can
// actually move; there is no crop pipeline to claim otherwise.
func buildTrackTrail(sightings []ports.TrackSighting, active bool, sessionEnd *time.Time) (trail []interface{}, current interface{}, zoom string) {
	trail = []interface{}{}
	zoom = "none"
	type segment struct {
		cameraID, cameraName string
		enteredAt, lastSeen  time.Time
	}
	var open *segment
	closeSegment := func(exitedAt *time.Time) {
		if open == nil {
			return
		}
		trail = append(trail, trackSightingJSON(open.cameraID, open.cameraName, open.enteredAt, exitedAt))
		open = nil
	}
	for _, sg := range sightings {
		if sg.PTZCapable {
			zoom = "ptz"
		} else {
			zoom = "none"
		}
		if open != nil && open.cameraID != sg.CameraID {
			at := sg.ObservedAt
			closeSegment(&at)
		}
		if open == nil {
			open = &segment{cameraID: sg.CameraID, cameraName: sg.CameraName, enteredAt: sg.ObservedAt}
		}
		open.lastSeen = sg.ObservedAt
	}
	if open != nil {
		if active {
			current = trackSightingJSON(open.cameraID, open.cameraName, open.enteredAt, nil)
			trail = append(trail, current)
		} else {
			exited := open.lastSeen
			if sessionEnd != nil && sessionEnd.After(open.enteredAt) {
				exited = *sessionEnd
			}
			closeSegment(&exited)
		}
	}
	return trail, current, zoom
}

func trackSightingJSON(cameraID, cameraName string, enteredAt time.Time, exitedAt *time.Time) map[string]interface{} {
	var exited interface{}
	if exitedAt != nil {
		exited = exitedAt.UTC().Format(time.RFC3339)
	}
	return map[string]interface{}{
		"camera_id":   cameraID,
		"camera_name": cameraName,
		"entered_at":  enteredAt.UTC().Format(time.RFC3339),
		"exited_at":   exited,
	}
}

// startTrackDesignation validates and stores one designation,
// auditing it. Shared by the person and cluster operator routes.
func (s *Server) startTrackDesignation(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims, personID, globalID string, ttlSec *float64) (ports.TrackDesignation, bool) {
	ttl, ok := trackTTL(ttlSec)
	if !ok {
		s.writeError(w, http.StatusBadRequest, "INVALID_TTL", "Tracking time must be between 1 minute and 4 hours.", nil)
		return ports.TrackDesignation{}, false
	}
	now := time.Now().UTC()
	expires := now.Add(ttl)
	des, err := s.personTracking.StartTrackDesignation(r.Context(), siteID, ports.TrackDesignation{
		SiteID: siteID, PersonID: personID, GlobalID: globalID,
		DesignatedBy: claims.UserID, DesignatedAt: now, ExpiresAt: &expires,
	})
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site or person not found", nil)
		return ports.TrackDesignation{}, false
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not start tracking.", err)
		return ports.TrackDesignation{}, false
	}
	details := map[string]interface{}{
		"designation_id": des.ID, "expires_at": expires.Format(time.RFC3339), "operator": claims.FullName,
	}
	if personID != "" {
		details["person_id"] = personID
	}
	if globalID != "" {
		details["global_id"] = globalID
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_TRACKING_STARTED", "person", details)
	return des, true
}

// stopTrackDesignation ends the target's live designation when there
// is one (stopping is idempotent) and audits a stop that actually
// ended something. False only when the store itself failed.
func (s *Server) stopTrackDesignation(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims, personID, globalID string) bool {
	des, err := s.personTracking.LatestTrackDesignation(r.Context(), siteID, personID, globalID)
	if errors.Is(err, ports.ErrNotFound) {
		return true // never designated: nothing to stop, nothing to audit
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not stop tracking.", err)
		return false
	}
	if !des.ActiveAt(time.Now()) {
		return true // already ended or lapsed: the state is the answer
	}
	if _, err := s.personTracking.EndTrackDesignation(r.Context(), siteID, des.ID, ports.TrackEndOperator); err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not stop tracking.", err)
		return false
	}
	details := map[string]interface{}{"designation_id": des.ID, "operator": claims.FullName}
	if personID != "" {
		details["person_id"] = personID
	}
	if globalID != "" {
		details["global_id"] = globalID
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "PERSON_TRACKING_STOPPED", "person", details)
	return true
}

type trackStartBody struct {
	TTLSec *float64 `json:"ttl_sec"`
}

// decodeTrackStartBody reads the optional start body. An empty body
// is valid (the default time box applies); a present body is decoded
// with the registry's strict decoder discipline.
func (s *Server) decodeTrackStartBody(w http.ResponseWriter, r *http.Request) (trackStartBody, bool) {
	var body trackStartBody
	if r.ContentLength == 0 {
		return body, true
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return body, false
	}
	return body, true
}

func (s *Server) handleStartPersonTrack(w http.ResponseWriter, r *http.Request, siteID, personID string, claims *UserClaims) {
	if s.personTracking == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	if _, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID); errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	} else if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	body, ok := s.decodeTrackStartBody(w, r)
	if !ok {
		return
	}
	if _, ok := s.startTrackDesignation(w, r, siteID, claims, personID, "", body.TTLSec); !ok {
		return
	}
	s.writeTrackSession(w, r, http.StatusCreated, siteID, personID, "")
}

func (s *Server) handleGetPersonTrack(w http.ResponseWriter, r *http.Request, siteID, personID string) {
	if _, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID); errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	} else if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	s.writeTrackSession(w, r, http.StatusOK, siteID, personID, "")
}

func (s *Server) handleStopPersonTrack(w http.ResponseWriter, r *http.Request, siteID, personID string, claims *UserClaims) {
	if s.personTracking == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	if _, err := s.personRegistry.FindRegistryPerson(r.Context(), siteID, personID); errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "person not found", nil)
		return
	} else if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the person.", err)
		return
	}
	if !s.stopTrackDesignation(w, r, siteID, claims, personID, "") {
		return
	}
	s.writeTrackSession(w, r, http.StatusOK, siteID, personID, "")
}

// handleSitePersonTracking routes /api/v1/sites/{site}/person-tracking:
// the cluster half of designated-person tracking. A registry person is
// designated under their registry entry instead; this resource exists
// so an operator can also follow one anonymous appearance cluster —
// the identity the coordinator merges sightings under before anyone
// is enrolled.
func (s *Server) handleSitePersonTracking(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.personTracking == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	if len(parts) != 5 {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown person tracking resource", nil)
		return
	}
	switch r.Method {
	case http.MethodGet, http.MethodDelete:
		globalID := strings.TrimSpace(r.URL.Query().Get("global_id"))
		if !validPersonField(globalID, maxGlobalIDLen) {
			s.writeError(w, http.StatusBadRequest, "INVALID_GLOBAL_ID", "A cluster id is required.", nil)
			return
		}
		if r.Method == http.MethodDelete {
			if !s.stopTrackDesignation(w, r, siteID, claims, "", globalID) {
				return
			}
		}
		s.writeTrackSession(w, r, http.StatusOK, siteID, "", globalID)
	case http.MethodPost:
		var body struct {
			GlobalID string   `json:"global_id"`
			TTLSec   *float64 `json:"ttl_sec"`
		}
		dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&body); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
			return
		}
		globalID := strings.TrimSpace(body.GlobalID)
		if !validPersonField(globalID, maxGlobalIDLen) {
			s.writeError(w, http.StatusBadRequest, "INVALID_GLOBAL_ID", "A cluster id of at most 200 characters is required.", nil)
			return
		}
		if _, ok := s.startTrackDesignation(w, r, siteID, claims, "", globalID, body.TTLSec); !ok {
			return
		}
		s.writeTrackSession(w, r, http.StatusCreated, siteID, "", globalID)
	default:
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET, POST or DELETE required", nil)
	}
}

// ---------------------------------------------------------------------------
// Edge relay (worker channel)
// ---------------------------------------------------------------------------

// handleEdgeTrackDesignations serves the site's live designation to
// its edge agents (worker-token auth): the relay document the
// coordinator's designation sync polls. At most one designation is
// ever live per site. Times travel as epoch seconds (float) — the
// coordinator's designations compare expiry against event time, in
// the same units as the event stream. The version is a content hash
// over what is served, so an agent whose held version matches can
// skip the document, exactly like the person-registry sync.
func (s *Server) handleEdgeTrackDesignations(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personTracking == nil {
		http.Error(w, `{"error":"person tracking unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	siteID := r.URL.Query().Get("site_id")
	if _, err := uuid.Parse(siteID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, siteID) {
		return
	}
	designations := make([]interface{}, 0, 1)
	version := sha256.New()
	version.Write([]byte(siteID))
	des, err := s.personTracking.ActiveTrackDesignation(r.Context(), siteID)
	if err != nil && !errors.Is(err, ports.ErrNotFound) {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if err == nil {
		var personID, globalID, expires interface{}
		if des.PersonID != "" {
			personID = des.PersonID
		}
		if des.GlobalID != "" {
			globalID = des.GlobalID
		}
		if des.ExpiresAt != nil {
			expires = epochSeconds(*des.ExpiresAt)
		}
		version.Write([]byte(des.ID))
		version.Write([]byte(des.PersonID))
		version.Write([]byte(des.GlobalID))
		version.Write([]byte(strconv.FormatInt(des.DesignatedAt.UnixNano(), 10)))
		if des.ExpiresAt != nil {
			version.Write([]byte(strconv.FormatInt(des.ExpiresAt.UnixNano(), 10)))
		}
		designations = append(designations, map[string]interface{}{
			"designation_id": des.ID,
			"person_id":      personID,
			"global_id":      globalID,
			"designated_at":  epochSeconds(des.DesignatedAt),
			"expires_at":     expires,
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":      siteID,
		"version":      hex.EncodeToString(version.Sum(nil)),
		"designations": designations,
	})
}

func epochSeconds(t time.Time) float64 {
	return float64(t.UnixNano()) / float64(time.Second)
}

// handleEdgeTrackSighting receives one sighting of the designated
// identity from the edge coordinator (worker-token auth). The
// sighting's natural key — designation, camera, observed moment — is
// the store's uniqueness, so a retried delivery after a lost answer
// stores nothing twice. A sighting naming a designation the site does
// not hold is refused: the edge can only report against designations
// this backend issued.
func (s *Server) handleEdgeTrackSighting(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personTracking == nil {
		http.Error(w, `{"error":"person tracking unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		SiteID        string    `json:"site_id"`
		DesignationID string    `json:"designation_id"`
		GlobalID      string    `json:"global_id"`
		CameraID      string    `json:"camera_id"`
		ObservedAt    time.Time `json:"observed_at"`
		FloorPosition []float64 `json:"floor_position"`
		PTZCapable    bool      `json:"ptz_capable"`
		PersonID      string    `json:"person_id"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !validTrackSighting(req.SiteID, req.DesignationID, req.GlobalID, req.CameraID, req.PersonID, req.ObservedAt, req.FloorPosition) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, req.SiteID) {
		return
	}
	sg := ports.TrackSighting{
		DesignationID: req.DesignationID, GlobalID: req.GlobalID,
		CameraID: req.CameraID, ObservedAt: req.ObservedAt,
		PTZCapable: req.PTZCapable, PersonID: req.PersonID,
	}
	if len(req.FloorPosition) == 2 {
		x, y := req.FloorPosition[0], req.FloorPosition[1]
		sg.FloorX, sg.FloorY = &x, &y
	}
	err := s.personTracking.RecordTrackSighting(r.Context(), req.SiteID, sg)
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"designation not found"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": true})
}

func validTrackSighting(siteID, designationID, globalID, cameraID, personID string, observedAt time.Time, floor []float64) bool {
	if _, err := uuid.Parse(siteID); err != nil {
		return false
	}
	if _, err := uuid.Parse(designationID); err != nil {
		return false
	}
	if globalID != "" && !validPersonField(globalID, maxGlobalIDLen) {
		return false
	}
	if !validPersonField(cameraID, maxCameraIDLen) {
		return false
	}
	if personID != "" {
		if _, err := uuid.Parse(personID); err != nil {
			return false
		}
	}
	if observedAt.IsZero() {
		return false
	}
	if len(floor) != 0 && len(floor) != 2 {
		return false
	}
	for _, v := range floor {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return false
		}
	}
	return true
}
