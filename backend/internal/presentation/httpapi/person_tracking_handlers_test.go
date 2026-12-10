package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"sort"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// fakePersonTracking mirrors the tracking store contract in memory:
// one live designation per site (a start ends the previous one,
// "expired" when its time box had already run out), idempotent
// stops and sighting storage keyed by (designation, camera, moment).
type fakePersonTracking struct {
	knownSites   map[string]bool
	persons      map[string]bool // site|registry id enrolled
	designations map[string]*ports.TrackDesignation
	sightings    map[string][]ports.TrackSighting // designation id
	cameraNames  map[string]string                // site|camera id -> name
}

func newFakePersonTracking(sites ...string) *fakePersonTracking {
	f := &fakePersonTracking{
		knownSites:   map[string]bool{},
		persons:      map[string]bool{},
		designations: map[string]*ports.TrackDesignation{},
		sightings:    map[string][]ports.TrackSighting{},
		cameraNames:  map[string]string{},
	}
	for _, s := range sites {
		f.knownSites[s] = true
	}
	return f
}

func (f *fakePersonTracking) StartTrackDesignation(_ context.Context, siteID string, d ports.TrackDesignation) (ports.TrackDesignation, error) {
	if !f.knownSites[siteID] {
		return ports.TrackDesignation{}, ports.ErrNotFound
	}
	if d.PersonID != "" && !f.persons[siteID+"|"+d.PersonID] {
		return ports.TrackDesignation{}, ports.ErrNotFound
	}
	now := time.Now()
	for _, existing := range f.designations {
		if existing.SiteID == siteID && existing.EndedAt == nil {
			reason := ports.TrackEndSuperseded
			if existing.ExpiresAt != nil && !now.Before(*existing.ExpiresAt) {
				reason = ports.TrackEndExpired
			}
			ended := now
			existing.EndedAt = &ended
			existing.EndReason = reason
		}
	}
	d.ID = uuid.NewString()
	d.SiteID = siteID
	stored := d
	f.designations[d.ID] = &stored
	return stored, nil
}

func (f *fakePersonTracking) EndTrackDesignation(_ context.Context, siteID, designationID, reason string) (ports.TrackDesignation, error) {
	d, ok := f.designations[designationID]
	if !ok || d.SiteID != siteID {
		return ports.TrackDesignation{}, ports.ErrNotFound
	}
	if d.EndedAt != nil {
		return *d, nil
	}
	now := time.Now()
	d.EndedAt = &now
	d.EndReason = reason
	return *d, nil
}

func (f *fakePersonTracking) LatestTrackDesignation(_ context.Context, siteID, personID, globalID string) (ports.TrackDesignation, error) {
	var best *ports.TrackDesignation
	for _, d := range f.designations {
		if d.SiteID != siteID {
			continue
		}
		if personID != "" && d.PersonID != personID {
			continue
		}
		if personID == "" && d.GlobalID != globalID {
			continue
		}
		if best == nil || d.DesignatedAt.After(best.DesignatedAt) {
			best = d
		}
	}
	if best == nil {
		return ports.TrackDesignation{}, ports.ErrNotFound
	}
	return *best, nil
}

func (f *fakePersonTracking) ActiveTrackDesignation(_ context.Context, siteID string) (ports.TrackDesignation, error) {
	now := time.Now()
	var best *ports.TrackDesignation
	for _, d := range f.designations {
		if d.SiteID != siteID || !d.ActiveAt(now) {
			continue
		}
		if best == nil || d.DesignatedAt.After(best.DesignatedAt) {
			best = d
		}
	}
	if best == nil {
		return ports.TrackDesignation{}, ports.ErrNotFound
	}
	return *best, nil
}

func (f *fakePersonTracking) RecordTrackSighting(_ context.Context, siteID string, sg ports.TrackSighting) error {
	d, ok := f.designations[sg.DesignationID]
	if !ok || d.SiteID != siteID {
		return ports.ErrNotFound
	}
	for _, existing := range f.sightings[sg.DesignationID] {
		if existing.CameraID == sg.CameraID && existing.ObservedAt.Equal(sg.ObservedAt) {
			return nil
		}
	}
	if name, ok := f.cameraNames[siteID+"|"+sg.CameraID]; ok {
		sg.CameraName = name
	}
	f.sightings[sg.DesignationID] = append(f.sightings[sg.DesignationID], sg)
	return nil
}

func (f *fakePersonTracking) ListTrackSightings(_ context.Context, siteID, designationID string, limit int) ([]ports.TrackSighting, error) {
	out := append([]ports.TrackSighting{}, f.sightings[designationID]...)
	sort.Slice(out, func(i, j int) bool { return out[i].ObservedAt.Before(out[j].ObservedAt) })
	if len(out) > limit {
		out = out[:limit]
	}
	return out, nil
}

// trackingServer builds a server with both person stores faked and
// one enrolled person in personSiteA, returning the person's id.
func trackingServer(t *testing.T) (*Server, *fakePersonRegistry, *fakePersonTracking, string) {
	t.Helper()
	reg := newFakePersonRegistry(personSiteA)
	track := newFakePersonTracking(personSiteA)
	s := personServer(t, reg)
	s.personTracking = track
	person, err := reg.CreateRegistryPerson(context.Background(), personSiteA,
		ports.Person{BusinessID: "E-100", FullName: "Sara Ali"}, "")
	if err != nil {
		t.Fatal(err)
	}
	track.persons[personSiteA+"|"+person.ID] = true
	return s, reg, track, person.ID
}

func trackRegistryRequest(s *Server, req *http.Request, siteID, path string) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	s.handleSitePersonRegistry(rec, req, siteID, personParts(path))
	return rec
}

func TestPersonTrackStartSessionAndSupersede(t *testing.T) {
	s, _, track, personID := trackingServer(t)
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + personID + "/track"

	// Never tracked: the session is honestly not-tracking.
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := trackRegistryRequest(s, req, personSiteA, path)
	if rec.Code != http.StatusOK {
		t.Fatalf("get before start: want 200, got %d", rec.Code)
	}
	if body := decodeBody(t, rec); body["status"] != "not_tracking" || body["live_feed"] != false {
		t.Fatalf("get before start: unexpected session %v", body)
	}

	// Start: 201 with an active session and the default time box.
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec = trackRegistryRequest(s, req, personSiteA, path)
	if rec.Code != http.StatusCreated {
		t.Fatalf("start: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	if body["status"] != "active" || body["person_id"] != personID {
		t.Fatalf("start: unexpected session %v", body)
	}
	if body["started_at"] == nil || body["expires_at"] == nil {
		t.Fatalf("start: session must carry its time box: %v", body)
	}
	first, err := track.ActiveTrackDesignation(context.Background(), personSiteA)
	if err != nil {
		t.Fatalf("store holds no live designation after start: %v", err)
	}

	// A second start supersedes the first (one identity at a time).
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{"ttl_sec": 600}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec = trackRegistryRequest(s, req, personSiteA, path)
	if rec.Code != http.StatusCreated {
		t.Fatalf("second start: want 201, got %d", rec.Code)
	}
	if track.designations[first.ID].EndReason != ports.TrackEndSuperseded {
		t.Fatalf("first designation must end superseded, got %q", track.designations[first.ID].EndReason)
	}
	second, err := track.ActiveTrackDesignation(context.Background(), personSiteA)
	if err != nil || second.ID == first.ID {
		t.Fatalf("second start must hold a new live designation: %v %+v", err, second)
	}
}

func TestPersonTrackStopIsIdempotentAndUnknownPersonRefused(t *testing.T) {
	s, _, _, personID := trackingServer(t)
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + personID + "/track"

	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	trackRegistryRequest(s, req, personSiteA, path)

	for i := 0; i < 2; i++ {
		req = httptest.NewRequest(http.MethodDelete, path, nil)
		req = req.WithContext(withOperator(personSiteA).Context())
		rec := trackRegistryRequest(s, req, personSiteA, path)
		if rec.Code != http.StatusOK {
			t.Fatalf("stop %d: want 200, got %d", i, rec.Code)
		}
		if body := decodeBody(t, rec); body["status"] != "ended" {
			t.Fatalf("stop %d: session must read ended, got %v", i, body)
		}
	}

	// A person who is not enrolled cannot be tracked.
	missing := "/api/v1/sites/" + personSiteA + "/person-registry/" + uuid.NewString() + "/track"
	req = httptest.NewRequest(http.MethodPost, missing, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := trackRegistryRequest(s, req, personSiteA, missing); rec.Code != http.StatusNotFound {
		t.Fatalf("unknown person start: want 404, got %d", rec.Code)
	}

	// A TTL below the floor is refused before the store is reached.
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{"ttl_sec": 10}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := trackRegistryRequest(s, req, personSiteA, path); rec.Code != http.StatusBadRequest {
		t.Fatalf("short ttl: want 400, got %d", rec.Code)
	}
}

func TestPersonTrackSightingsBuildTheTrail(t *testing.T) {
	s, _, track, personID := trackingServer(t)
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + personID + "/track"
	track.cameraNames[personSiteA+"|cam-1"] = "Gate"
	track.cameraNames[personSiteA+"|cam-2"] = "Line 3"

	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	trackRegistryRequest(s, req, personSiteA, path)
	des, err := track.ActiveTrackDesignation(context.Background(), personSiteA)
	if err != nil {
		t.Fatal(err)
	}

	base := time.Date(2026, 12, 9, 10, 0, 0, 0, time.UTC)
	post := func(camera string, at time.Time, ptz bool) *httptest.ResponseRecorder {
		body := map[string]interface{}{
			"site_id": personSiteA, "designation_id": des.ID, "global_id": "g-1",
			"camera_id": camera, "observed_at": at.Format(time.RFC3339),
			"floor_position": []float64{1.5, 2.5}, "ptz_capable": ptz, "person_id": personID,
		}
		r := httptest.NewRequest(http.MethodPost, "/api/v1/edge/track-sightings", jsonBody(t, body))
		rec := httptest.NewRecorder()
		s.handleEdgeTrackSighting(rec, r)
		return rec
	}
	if rec := post("cam-1", base, false); rec.Code != http.StatusOK {
		t.Fatalf("sighting 1: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	if rec := post("cam-1", base, false); rec.Code != http.StatusOK {
		t.Fatalf("duplicate sighting: want 200, got %d", rec.Code)
	}
	if rec := post("cam-2", base.Add(2*time.Minute), true); rec.Code != http.StatusOK {
		t.Fatalf("sighting 2: want 200, got %d", rec.Code)
	}

	req = httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := trackRegistryRequest(s, req, personSiteA, path)
	body := decodeBody(t, rec)
	trail, _ := body["trail"].([]interface{})
	if len(trail) != 2 {
		t.Fatalf("trail must fold sightings into 2 camera segments, got %v", body["trail"])
	}
	first, _ := trail[0].(map[string]interface{})
	second, _ := trail[1].(map[string]interface{})
	if first["camera_name"] != "Gate" || first["exited_at"] == nil {
		t.Fatalf("first segment must be the named, closed Gate stay: %v", first)
	}
	if second["camera_name"] != "Line 3" || second["exited_at"] != nil {
		t.Fatalf("second segment must be the open current stay: %v", second)
	}
	current, _ := body["current"].(map[string]interface{})
	if current == nil || current["camera_id"] != "cam-2" {
		t.Fatalf("current position must be cam-2: %v", body["current"])
	}
	if body["zoom_mode"] != "ptz" {
		t.Fatalf("zoom must follow the current camera's PTZ capability: %v", body["zoom_mode"])
	}
}

func TestEdgeTrackRelayDocumentAndRefusals(t *testing.T) {
	s, _, track, personID := trackingServer(t)
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + personID + "/track"
	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	trackRegistryRequest(s, req, personSiteA, path)
	des, err := track.ActiveTrackDesignation(context.Background(), personSiteA)
	if err != nil {
		t.Fatal(err)
	}

	// The relay document serves the live designation in epoch units.
	r := httptest.NewRequest(http.MethodGet, "/api/v1/edge/track-designations?site_id="+personSiteA, nil)
	rec := httptest.NewRecorder()
	s.handleEdgeTrackDesignations(rec, r)
	if rec.Code != http.StatusOK {
		t.Fatalf("document: want 200, got %d", rec.Code)
	}
	doc := decodeBody(t, rec)
	served, _ := doc["designations"].([]interface{})
	if len(served) != 1 {
		t.Fatalf("document must serve exactly the live designation: %v", doc)
	}
	entry, _ := served[0].(map[string]interface{})
	if entry["designation_id"] != des.ID || entry["person_id"] != personID || entry["global_id"] != nil {
		t.Fatalf("document entry mismatch: %v", entry)
	}
	if _, ok := entry["designated_at"].(float64); !ok {
		t.Fatalf("designated_at must travel as epoch seconds: %v", entry)
	}
	if doc["version"] == "" || doc["version"] == nil {
		t.Fatalf("document must carry a version: %v", doc)
	}

	// A worker token bound to another site is refused.
	r = httptest.NewRequest(http.MethodGet, "/api/v1/edge/track-designations?site_id="+personSiteA, nil)
	r = r.WithContext(context.WithValue(r.Context(), "worker_site_id", personSiteB))
	rec = httptest.NewRecorder()
	s.handleEdgeTrackDesignations(rec, r)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("cross-site worker token: want 403, got %d", rec.Code)
	}

	// A sighting naming a designation the site does not hold: 404.
	body := map[string]interface{}{
		"site_id": personSiteA, "designation_id": uuid.NewString(), "global_id": "g-1",
		"camera_id": "cam-1", "observed_at": time.Now().UTC().Format(time.RFC3339),
		"floor_position": nil, "ptz_capable": false, "person_id": nil,
	}
	r = httptest.NewRequest(http.MethodPost, "/api/v1/edge/track-sightings", jsonBody(t, body))
	rec = httptest.NewRecorder()
	s.handleEdgeTrackSighting(rec, r)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("unknown designation sighting: want 404, got %d", rec.Code)
	}

	// A malformed sighting (no camera) is refused before the store.
	body["designation_id"] = des.ID
	body["camera_id"] = ""
	r = httptest.NewRequest(http.MethodPost, "/api/v1/edge/track-sightings", jsonBody(t, body))
	rec = httptest.NewRecorder()
	s.handleEdgeTrackSighting(rec, r)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("malformed sighting: want 400, got %d", rec.Code)
	}
}

func TestClusterTrackLifecycleAndExpiry(t *testing.T) {
	s, _, track, _ := trackingServer(t)
	path := "/api/v1/sites/" + personSiteA + "/person-tracking"

	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{"global_id": "cluster-9"}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := httptest.NewRecorder()
	s.handleSitePersonTracking(rec, req, personSiteA, personParts(path))
	if rec.Code != http.StatusCreated {
		t.Fatalf("cluster start: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	if body := decodeBody(t, rec); body["status"] != "active" || body["global_id"] != "cluster-9" {
		t.Fatalf("cluster start: unexpected session %v", body)
	}

	// Missing cluster id: refused on both write and read.
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec = httptest.NewRecorder()
	s.handleSitePersonTracking(rec, req, personSiteA, personParts(path))
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("cluster start without id: want 400, got %d", rec.Code)
	}

	req = httptest.NewRequest(http.MethodDelete, path+"?global_id=cluster-9", nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec = httptest.NewRecorder()
	s.handleSitePersonTracking(rec, req, personSiteA, personParts(path))
	if rec.Code != http.StatusOK {
		t.Fatalf("cluster stop: want 200, got %d", rec.Code)
	}
	if body := decodeBody(t, rec); body["status"] != "ended" {
		t.Fatalf("cluster stop: session must read ended, got %v", body)
	}

	// A designation whose time box lapsed reads ended and leaves the
	// relay document, without anyone closing it.
	past := time.Now().Add(-2 * time.Hour)
	expires := past.Add(30 * time.Minute)
	lapsed := ports.TrackDesignation{
		ID: uuid.NewString(), SiteID: personSiteA, GlobalID: "cluster-old",
		DesignatedAt: past, ExpiresAt: &expires,
	}
	track.designations[lapsed.ID] = &lapsed
	req = httptest.NewRequest(http.MethodGet, path+"?global_id=cluster-old", nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec = httptest.NewRecorder()
	s.handleSitePersonTracking(rec, req, personSiteA, personParts(path))
	if body := decodeBody(t, rec); body["status"] != "ended" {
		t.Fatalf("lapsed designation must read ended, got %v", body)
	}
	r := httptest.NewRequest(http.MethodGet, "/api/v1/edge/track-designations?site_id="+personSiteA, nil)
	rec = httptest.NewRecorder()
	s.handleEdgeTrackDesignations(rec, r)
	doc := decodeBody(t, rec)
	if served, _ := doc["designations"].([]interface{}); len(served) != 0 {
		t.Fatalf("lapsed designation must leave the relay document: %v", doc)
	}
}
