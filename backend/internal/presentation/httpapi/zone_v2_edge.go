package httpapi

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"sort"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// The edge floor-plan sync: how an edge agent receives the site's Zone
// Engine v2 plan (floor zones, doors, per-camera calibrations) for its
// worker.zones_sync FloorPlanStore.
//
// The operator routes that own this data (/api/v1/sites/{site}/zones-v2,
// /doors, /cameras/{camera}/calibration) sit behind the operator session
// middleware, which refuses the worker service token by design (the
// ORDER 2/3 hardening in middleware.go: the service token is scoped to
// /api/v1/edge/*). This twin serves the same three envelopes behind
// workerAuthMiddleware, in one document, in the shape of
// GET /api/v1/edge/person-registry:
//
//	{
//	  "site_id": "<uuid>",
//	  "version": "<sha256 of the three documents>",
//	  "zones": {"zones": [floorZoneJSON, ...]},
//	  "doors": {"doors": [floorDoorJSON, ...]},
//	  "calibrations": {"<camera_id>": {"calibration": calibrationOut | null}}
//	}
//
// That is exactly the combined document
// worker.zones_sync.plan.build_plan consumes: the zones and doors values
// are the operator envelopes unchanged (zoneOut/doorOut, door kinds and
// dwell fields included), each calibration value is the operator
// calibration envelope (calibrationOut, with the server-computed
// homography), and the top-level site_id is the one the sync client
// cross-checks against its own site before applying anything. Serving
// one document also means one consistent snapshot: a plan can never mix
// a zones edit with the doors from before it. A camera with no stored
// calibration is served a null calibration — a normal state, never an
// error — and a site with no plan yet serves empty lists.
//
// The route is read-only and writes no audit rows: a sync poll must not
// spam the audit log (the person-registry sync precedent). Zone and door
// lists are served in id order so the document — and both content hashes
// over it, this version and the client's own — is stable for an
// unchanged plan.
func (s *Server) handleEdgeZonesV2(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.floorPlan == nil {
		http.Error(w, `{"error":"zone engine v2 unavailable"}`, http.StatusServiceUnavailable)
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
	ctx := r.Context()
	// An unknown site is a 404, not an empty plan: an agent configured
	// with a mistyped site id would otherwise sync "no zones" forever
	// and stay silent. SiteName is the store's existence probe ("" when
	// unknown); when no site store is wired the check cannot run and is
	// skipped — the production constructor wires it from the same
	// repository as the floor-plan store.
	if s.siteStore != nil && s.siteStore.SiteName(ctx, siteID) == "" {
		http.Error(w, `{"error":"site not found"}`, http.StatusNotFound)
		return
	}
	zones, err := s.floorPlan.ListFloorZones(ctx, siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	doors, err := s.floorPlan.ListFloorDoors(ctx, siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	zoneList := make([]map[string]interface{}, 0, len(zones))
	for _, z := range zones {
		zoneList = append(zoneList, zoneOut(z))
	}
	sort.Slice(zoneList, func(i, j int) bool { return zoneList[i]["id"].(string) < zoneList[j]["id"].(string) })
	doorList := make([]map[string]interface{}, 0, len(doors))
	for _, d := range doors {
		doorList = append(doorList, doorOut(d))
	}
	sort.Slice(doorList, func(i, j int) bool { return doorList[i]["id"].(string) < doorList[j]["id"].(string) })
	zonesDoc := map[string]interface{}{"zones": zoneList}
	doorsDoc := map[string]interface{}{"doors": doorList}
	// Calibrations are enumerated over the site's registered cameras:
	// every camera the worker may run gets an entry, calibrated or null.
	// Without a camera registry the document simply carries none.
	calibrations := map[string]interface{}{}
	if s.cameraPort != nil {
		cameras, err := s.cameraPort.GetCameras(ctx, siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		for _, cam := range cameras {
			if cam == nil {
				continue
			}
			cal, err := s.floorPlan.Calibration(ctx, siteID, cam.CameraID)
			if errors.Is(err, ports.ErrNotFound) {
				calibrations[cam.CameraID] = map[string]interface{}{"calibration": nil}
				continue
			}
			if err != nil {
				s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
				return
			}
			calibrations[cam.CameraID] = map[string]interface{}{"calibration": calibrationOut(cal)}
		}
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":      siteID,
		"version":      edgeZonesVersion(zonesDoc, doorsDoc, calibrations),
		"zones":        zonesDoc,
		"doors":        doorsDoc,
		"calibrations": calibrations,
	})
}

// edgeZonesVersion is the served plan's content hash: it changes exactly
// when any of the three documents changes. The documents are the DTO
// maps the handler is about to write, marshalled with encoding/json
// (map keys sort deterministically), so an unchanged plan hashes
// identically on every poll.
func edgeZonesVersion(documents ...map[string]interface{}) string {
	h := sha256.New()
	for _, doc := range documents {
		raw, err := json.Marshal(doc)
		if err != nil {
			continue // these DTO maps always marshal; a failure must not wedge the sync
		}
		h.Write(raw)
	}
	return hex.EncodeToString(h.Sum(nil))
}
