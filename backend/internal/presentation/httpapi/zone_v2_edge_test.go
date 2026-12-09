package httpapi

import (
	"context"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// The fakes' halves for the edge floor-plan tests. The floor-plan store
// is the zone handlers' fakeFloorPlan; the two stubs below cover only
// what handleEdgeZonesV2 reads from the rest of the server: SiteName
// (the site-existence probe) and the camera registry (the calibration
// enumeration). Everything else on those interfaces returns zero values.

type edgeZonesSiteStore struct {
	names map[string]string
}

var _ ports.SiteStore = (*edgeZonesSiteStore)(nil)

func (s *edgeZonesSiteStore) ListSites(context.Context) ([]ports.SiteRecord, error) {
	out := []ports.SiteRecord{}
	for id, name := range s.names {
		out = append(out, ports.SiteRecord{ID: id, Name: name})
	}
	return out, nil
}

func (s *edgeZonesSiteStore) CreateSite(_ context.Context, rec ports.SiteRecord) error {
	s.names[rec.ID] = rec.Name
	return nil
}

func (s *edgeZonesSiteStore) ListActiveSiteIDs(context.Context) []string {
	out := []string{}
	for id := range s.names {
		out = append(out, id)
	}
	return out
}

func (s *edgeZonesSiteStore) SiteTimezone(context.Context, string) string { return "" }

func (s *edgeZonesSiteStore) ListZones(context.Context, string) ([]ports.ZoneRow, error) {
	return nil, nil
}

func (s *edgeZonesSiteStore) SiteMetricCounts(context.Context, string) (map[string]int, error) {
	return map[string]int{}, nil
}

func (s *edgeZonesSiteStore) ExportEventRows(context.Context, string) ([][]string, error) {
	return nil, nil
}

func (s *edgeZonesSiteStore) ExportEmployeeRows(context.Context, string) ([][]string, error) {
	return nil, nil
}

func (s *edgeZonesSiteStore) SiteName(_ context.Context, siteID string) string {
	return s.names[siteID]
}

type edgeZonesCameraRegistry struct {
	bySite map[string][]*ports.Camera
}

var _ ports.CameraRegistryPort = (*edgeZonesCameraRegistry)(nil)

func (c *edgeZonesCameraRegistry) RegisterCamera(context.Context, *ports.Camera) error {
	return nil
}

func (c *edgeZonesCameraRegistry) GetCameras(_ context.Context, siteID string) ([]*ports.Camera, error) {
	return c.bySite[siteID], nil
}

func (c *edgeZonesCameraRegistry) GetCamera(_ context.Context, siteID, cameraID string) (*ports.Camera, error) {
	for _, cam := range c.bySite[siteID] {
		if cam.CameraID == cameraID {
			return cam, nil
		}
	}
	return nil, ports.ErrNotFound
}

const (
	edgeZonesOtherSite   = "22222222-2222-4222-8222-222222222222"
	edgeZonesUnknownSite = "33333333-3333-4333-8333-333333333333"
)

func edgeZonesServer(f *fakeFloorPlan, knownSites map[string]string, cameras map[string][]*ports.Camera) *Server {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	s.siteStore = &edgeZonesSiteStore{names: knownSites}
	s.cameraPort = &edgeZonesCameraRegistry{bySite: cameras}
	return s
}

func edgeZonesRequest(siteID, siteScope string) *http.Request {
	req := httptest.NewRequest(http.MethodGet, "/api/v1/edge/zones-v2?site_id="+siteID, nil)
	if siteScope != "" {
		req = req.WithContext(context.WithValue(req.Context(), "worker_site_id", siteScope))
	}
	return req
}

// TestEdgeZonesV2ServesClientDocument pins the served document against
// the worker parser's contract (worker/zones_sync/plan.py build_plan):
// the top level carries site_id and a stable version; zones and doors
// are the operator envelopes unchanged; calibrations are keyed by
// camera, each value the operator calibration envelope or null.
func TestEdgeZonesV2ServesClientDocument(t *testing.T) {
	f := newFakeFloorPlan()
	threshold := 20
	f.zones["smoking-1"] = ports.FloorZone{
		ID: "smoking-1", Type: "smoking_forbidden", Name: "Smoking ban area",
		Polygon: []ports.FloorPoint{{X: 0, Y: 0}, {X: 10, Y: 0}, {X: 10, Y: 5}, {X: 0, Y: 5}},
		Schedule: []ports.ZoneScheduleWindow{
			{Days: []int{0, 1, 2, 3, 4}, StartMin: 480, EndMin: 1020},
		},
		HysteresisM: 0.5, MinDwellSec: 3,
	}
	f.doors["bath-1"] = ports.FloorDoor{
		ID: "bath-1", Name: "Bathroom",
		OuterA: ports.FloorPoint{X: 0, Y: 0}, OuterB: ports.FloorPoint{X: 1, Y: 0},
		InnerA: ports.FloorPoint{X: 0, Y: 1}, InnerB: ports.FloorPoint{X: 1, Y: 1},
		InsidePoint:       ports.FloorPoint{X: 0.5, Y: 2},
		LoiterSec:         10,
		TailgateWindowSec: 1.5,
		Kind:              ports.DoorKindDwell, DwellThresholdMin: &threshold, DwellAlertInbox: true,
	}
	f.doors["gate-a"] = ports.FloorDoor{
		ID: "gate-a", Name: "Main gate",
		OuterA: ports.FloorPoint{X: 0, Y: 0}, OuterB: ports.FloorPoint{X: 2, Y: 0},
		InnerA: ports.FloorPoint{X: 0, Y: 0.8}, InnerB: ports.FloorPoint{X: 2, Y: 0.8},
		InsidePoint:       ports.FloorPoint{X: 1, Y: 2},
		LoiterSec:         10,
		TailgateWindowSec: 1.5,
	}
	// The exact 0.05-scale correspondences of the operator calibration
	// tests: the served homography must be that scale with ~0 error.
	f.cals["cam1"] = ports.CameraCalibration{CameraID: "cam1", Correspondences: []ports.FloorCorrespondence{
		{Image: ports.FloorPoint{X: 0, Y: 0}, Floor: ports.FloorPoint{X: 0, Y: 0}},
		{Image: ports.FloorPoint{X: 100, Y: 0}, Floor: ports.FloorPoint{X: 5, Y: 0}},
		{Image: ports.FloorPoint{X: 100, Y: 80}, Floor: ports.FloorPoint{X: 5, Y: 4}},
		{Image: ports.FloorPoint{X: 0, Y: 80}, Floor: ports.FloorPoint{X: 0, Y: 4}},
	}}
	s := edgeZonesServer(f,
		map[string]string{zoneSite: "Plant 1"},
		map[string][]*ports.Camera{zoneSite: {{CameraID: "cam1"}, {CameraID: "cam2"}}})

	call := func(req *http.Request) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		s.handleEdgeZonesV2(rec, req)
		return rec
	}
	rec := call(edgeZonesRequest(zoneSite, ""))
	if rec.Code != http.StatusOK {
		t.Fatalf("sync: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	doc := decodeBody(t, rec)
	if doc["site_id"] != zoneSite {
		t.Fatalf("sync: wrong site %v", doc["site_id"])
	}
	version, _ := doc["version"].(string)
	if version == "" {
		t.Fatal("sync: no version")
	}
	if rec := call(edgeZonesRequest(zoneSite, "")); decodeBody(t, rec)["version"] != version {
		t.Fatal("sync: version moved over an unchanged plan")
	}

	// The zones value is the operator envelope, unchanged.
	zonesDoc, _ := doc["zones"].(map[string]interface{})
	zones, _ := zonesDoc["zones"].([]interface{})
	if len(zones) != 1 {
		t.Fatalf("sync: want one zone, got %v", doc["zones"])
	}
	zone, _ := zones[0].(map[string]interface{})
	if zone["id"] != "smoking-1" || zone["type"] != "smoking_forbidden" ||
		zone["hysteresis_m"] != 0.5 || zone["min_dwell_sec"] != float64(3) {
		t.Fatalf("sync: unexpected zone %v", zone)
	}
	schedule, _ := zone["schedule"].(map[string]interface{})
	windows, _ := schedule["windows"].([]interface{})
	if len(windows) != 1 {
		t.Fatalf("sync: want one schedule window, got %v", zone["schedule"])
	}
	window, _ := windows[0].(map[string]interface{})
	if window["start_min"] != float64(480) || window["end_min"] != float64(1020) {
		t.Fatalf("sync: unexpected window %v", window)
	}

	// Doors come in id order; the dwell door carries its 00037 fields,
	// the entrance door does not grow them.
	doorsDoc, _ := doc["doors"].(map[string]interface{})
	doors, _ := doorsDoc["doors"].([]interface{})
	if len(doors) != 2 {
		t.Fatalf("sync: want two doors, got %v", doc["doors"])
	}
	dwell, _ := doors[0].(map[string]interface{})
	if dwell["id"] != "bath-1" || dwell["kind"] != "dwell" ||
		dwell["dwell_threshold_min"] != float64(20) || dwell["dwell_alert_inbox"] != true {
		t.Fatalf("sync: unexpected dwell door %v", dwell)
	}
	entrance, _ := doors[1].(map[string]interface{})
	if entrance["id"] != "gate-a" || entrance["kind"] != "entrance" {
		t.Fatalf("sync: unexpected entrance door %v", entrance)
	}
	if _, present := entrance["dwell_threshold_min"]; present {
		t.Fatalf("sync: entrance door grew dwell fields: %v", entrance)
	}

	// Calibrations are keyed by camera: cam1 serves its calibrationOut
	// with the server-computed homography, cam2 is null, not an error.
	calibrations, _ := doc["calibrations"].(map[string]interface{})
	if len(calibrations) != 2 {
		t.Fatalf("sync: want two calibration entries, got %v", doc["calibrations"])
	}
	cam1Doc, _ := calibrations["cam1"].(map[string]interface{})
	cal, _ := cam1Doc["calibration"].(map[string]interface{})
	if cal["camera_id"] != "cam1" {
		t.Fatalf("sync: calibration names %v", cal["camera_id"])
	}
	homography, _ := cal["homography"].([]interface{})
	if len(homography) != 3 {
		t.Fatalf("sync: want a 3x3 homography, got %v", cal["homography"])
	}
	row0, _ := homography[0].([]interface{})
	if got, _ := row0[0].(float64); math.Abs(got-0.05) > 1e-9 {
		t.Fatalf("sync: homography scale = %v, want 0.05", row0[0])
	}
	reprojection, _ := cal["reprojection"].(map[string]interface{})
	if reprojection["points"] != float64(4) {
		t.Fatalf("sync: unexpected reprojection %v", reprojection)
	}
	cam2Doc, _ := calibrations["cam2"].(map[string]interface{})
	if cal, present := cam2Doc["calibration"]; !present || cal != nil {
		t.Fatalf("sync: cam2 calibration must be present and null, got %v", cam2Doc)
	}
}

func TestEdgeZonesV2ScopeExistenceAndMethod(t *testing.T) {
	f := newFakeFloorPlan()
	s := edgeZonesServer(f,
		map[string]string{zoneSite: "Plant 1"},
		map[string][]*ports.Camera{zoneSite: {}})
	call := func(req *http.Request) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		s.handleEdgeZonesV2(rec, req)
		return rec
	}
	// A site-bound token may read only its own site's plan.
	if rec := call(edgeZonesRequest(zoneSite, edgeZonesOtherSite)); rec.Code != http.StatusForbidden {
		t.Fatalf("cross-site token: want 403, got %d", rec.Code)
	}
	if rec := call(edgeZonesRequest(zoneSite, zoneSite)); rec.Code != http.StatusOK {
		t.Fatalf("own-site token: want 200, got %d", rec.Code)
	}
	// An unknown site is a 404, not an empty plan.
	if rec := call(edgeZonesRequest(edgeZonesUnknownSite, "")); rec.Code != http.StatusNotFound {
		t.Fatalf("unknown site: want 404, got %d", rec.Code)
	}
	// A missing site id is a 400, and POST is refused.
	bad := httptest.NewRequest(http.MethodGet, "/api/v1/edge/zones-v2", nil)
	if rec := call(bad); rec.Code != http.StatusBadRequest {
		t.Fatalf("sync without site: want 400, got %d", rec.Code)
	}
	post := httptest.NewRequest(http.MethodPost, "/api/v1/edge/zones-v2?site_id="+zoneSite, nil)
	if rec := call(post); rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("sync POST: want 405, got %d", rec.Code)
	}
	// Without the floor-plan store the route is unavailable.
	bare := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	rec := httptest.NewRecorder()
	bare.handleEdgeZonesV2(rec, edgeZonesRequest(zoneSite, ""))
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("sync without store: want 503, got %d", rec.Code)
	}
}

// TestEdgeZonesV2EmptySite: a known site with no plan yet is a
// legitimate sync — empty lists (arrays, not null) and a null
// calibration per camera — not an error.
func TestEdgeZonesV2EmptySite(t *testing.T) {
	f := newFakeFloorPlan()
	s := edgeZonesServer(f,
		map[string]string{zoneSite: "Plant 1"},
		map[string][]*ports.Camera{zoneSite: {{CameraID: "cam1"}}})
	rec := httptest.NewRecorder()
	s.handleEdgeZonesV2(rec, edgeZonesRequest(zoneSite, ""))
	if rec.Code != http.StatusOK {
		t.Fatalf("empty site: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	body := rec.Body.String()
	if !strings.Contains(body, `"zones":[]`) || !strings.Contains(body, `"doors":[]`) {
		t.Fatalf("empty site: lists must be empty arrays, not null: %s", body)
	}
	doc := decodeBody(t, rec)
	calibrations, _ := doc["calibrations"].(map[string]interface{})
	cam1Doc, _ := calibrations["cam1"].(map[string]interface{})
	if cal, present := cam1Doc["calibration"]; !present || cal != nil {
		t.Fatalf("empty site: cam1 calibration must be present and null, got %v", calibrations)
	}
}
