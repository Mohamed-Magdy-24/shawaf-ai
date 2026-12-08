package httpapi

import (
	"context"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type fakeFloorPlan struct {
	zones map[string]ports.FloorZone
	doors map[string]ports.FloorDoor
	cals  map[string]ports.CameraCalibration
}

func newFakeFloorPlan() *fakeFloorPlan {
	return &fakeFloorPlan{zones: map[string]ports.FloorZone{}, doors: map[string]ports.FloorDoor{}, cals: map[string]ports.CameraCalibration{}}
}

func (f *fakeFloorPlan) ListFloorZones(context.Context, string) ([]ports.FloorZone, error) {
	out := []ports.FloorZone{}
	for _, z := range f.zones {
		out = append(out, z)
	}
	return out, nil
}
func (f *fakeFloorPlan) FloorZone(_ context.Context, _, id string) (ports.FloorZone, error) {
	z, ok := f.zones[id]
	if !ok {
		return z, ports.ErrNotFound
	}
	return z, nil
}
func (f *fakeFloorPlan) CreateFloorZone(_ context.Context, _ string, z ports.FloorZone) error {
	if _, ok := f.zones[z.ID]; ok {
		return ports.ErrConflict
	}
	f.zones[z.ID] = z
	return nil
}
func (f *fakeFloorPlan) PutFloorZone(_ context.Context, _ string, z ports.FloorZone) error {
	f.zones[z.ID] = z
	return nil
}
func (f *fakeFloorPlan) DeleteFloorZone(_ context.Context, _, id string) error {
	delete(f.zones, id)
	return nil
}
func (f *fakeFloorPlan) ListFloorDoors(context.Context, string) ([]ports.FloorDoor, error) {
	out := []ports.FloorDoor{}
	for _, d := range f.doors {
		out = append(out, d)
	}
	return out, nil
}
func (f *fakeFloorPlan) FloorDoor(_ context.Context, _, id string) (ports.FloorDoor, error) {
	d, ok := f.doors[id]
	if !ok {
		return d, ports.ErrNotFound
	}
	return d, nil
}
func (f *fakeFloorPlan) CreateFloorDoor(_ context.Context, _ string, d ports.FloorDoor) error {
	if _, ok := f.doors[d.ID]; ok {
		return ports.ErrConflict
	}
	f.doors[d.ID] = d
	return nil
}
func (f *fakeFloorPlan) PutFloorDoor(_ context.Context, _ string, d ports.FloorDoor) error {
	f.doors[d.ID] = d
	return nil
}
func (f *fakeFloorPlan) DeleteFloorDoor(_ context.Context, _, id string) error {
	delete(f.doors, id)
	return nil
}
func (f *fakeFloorPlan) Calibration(_ context.Context, _, cam string) (ports.CameraCalibration, error) {
	c, ok := f.cals[cam]
	if !ok {
		return c, ports.ErrNotFound
	}
	return c, nil
}
func (f *fakeFloorPlan) SetCalibration(_ context.Context, _, cam string, c ports.CameraCalibration) error {
	if cam == "ghost" {
		return ports.ErrNotFound
	}
	f.cals[cam] = c
	return nil
}
func (f *fakeFloorPlan) DeleteCalibration(_ context.Context, _, cam string) error {
	delete(f.cals, cam)
	return nil
}

const zoneSite = "11111111-1111-4111-8111-111111111111"

func zoneAdminReq(method, body string) *http.Request {
	r := httptest.NewRequest(method, "/", strings.NewReader(body))
	return r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "root", Role: "admin"}))
}

func zoneOperatorReq(method, body string) *http.Request {
	r := httptest.NewRequest(method, "/", strings.NewReader(body))
	return r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "op", Role: "operator", SiteIDs: []string{zoneSite}}))
}

const zoneBody = `{"id":"smoking-1","type":"smoking_forbidden","name":"Smoking ban area","polygon":[[0,0],[10,0],[10,5],[0,5]]}`

func TestFloorZoneCreateGetListDelete(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f

	rec := httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodPost, zoneBody), zoneSite, nil)
	if rec.Code != 201 || !strings.Contains(rec.Body.String(), `"hysteresis_m":0.3`) || !strings.Contains(rec.Body.String(), `"min_dwell_sec":2`) {
		t.Fatalf("create with worker defaults: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodPost, zoneBody), zoneSite, nil)
	if rec.Code != 409 {
		t.Fatalf("duplicate create must be 409, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, []string{"smoking-1"})
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"type":"smoking_forbidden"`) {
		t.Fatalf("get: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"zones":[`) {
		t.Fatalf("list: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, []string{"nope"})
	if rec.Code != 404 {
		t.Fatalf("missing zone must be 404, got %d", rec.Code)
	}
	// Replace via PUT with an explicit schedule and tuning.
	put := `{"type":"smoking_forbidden","polygon":[[0,0],[10,0],[10,5],[0,5]],"schedule":{"windows":[{"days":[0,1,2,3,4],"start_min":480,"end_min":1020}]},"hysteresis_m":0.5,"min_dwell_sec":3}`
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodPut, put), zoneSite, []string{"smoking-1"})
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"start_min":480`) || !strings.Contains(rec.Body.String(), `"hysteresis_m":0.5`) {
		t.Fatalf("put: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodDelete, ""), zoneSite, []string{"smoking-1"})
	if rec.Code != 200 || len(f.zones) != 0 {
		t.Fatalf("delete: %d", rec.Code)
	}
}

func TestFloorZoneWritesAreAdminOnly(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	for _, tc := range []struct {
		method string
		rest   []string
	}{
		{http.MethodPost, nil},
		{http.MethodPut, []string{"smoking-1"}},
		{http.MethodDelete, []string{"smoking-1"}},
	} {
		rec := httptest.NewRecorder()
		s.handleFloorZones(rec, zoneOperatorReq(tc.method, zoneBody), zoneSite, tc.rest)
		if rec.Code != 403 {
			t.Fatalf("operator %s must be 403, got %d", tc.method, rec.Code)
		}
	}
	if len(f.zones) != 0 {
		t.Fatal("operator writes must not reach the store")
	}
}

func TestFloorZoneValidation(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = newFakeFloorPlan()
	for _, bad := range []string{
		`{"id":"z","type":"dance_floor","polygon":[[0,0],[1,0],[1,1]]}`,
		`{"id":"z","type":"ppe_required","polygon":[[0,0],[1,0]]}`,
		`{"id":"z","type":"ppe_required","polygon":[[0,0],[1,0],[1,1]],"hysteresis_m":-0.1}`,
		`{"id":"z","type":"ppe_required","polygon":[[0,0],[1,0],[1,1]],"schedule":{"windows":[{"days":[7],"start_min":0,"end_min":60}]}}`,
		`{"id":"z","type":"ppe_required","polygon":[[0,0],[1,0],[1,1]],"schedule":{"windows":[{"days":null,"start_min":60,"end_min":60}]}}`,
		`{"id":"","type":"ppe_required","polygon":[[0,0],[1,0],[1,1]]}`,
		`{"id":"z","type":"ppe_required","polygon":[[0,0],[1,0],[1,1]],"bogus":1}`,
	} {
		rec := httptest.NewRecorder()
		s.handleFloorZones(rec, zoneAdminReq(http.MethodPost, bad), zoneSite, nil)
		if rec.Code != 400 {
			t.Fatalf("bad zone accepted (%d): %s", rec.Code, bad)
		}
	}
	// A wrapping schedule (night shift) is valid.
	rec := httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodPost, `{"id":"night","type":"restricted_entry","polygon":[[0,0],[4,0],[4,4],[0,4]],"schedule":{"windows":[{"days":null,"start_min":1320,"end_min":360}]}}`), zoneSite, nil)
	if rec.Code != 201 {
		t.Fatalf("wrapping schedule must be accepted: %d %s", rec.Code, rec.Body.String())
	}
	// Body id disagreeing with the path id is refused on PUT.
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodPut, `{"id":"other","type":"ppe_required","polygon":[[0,0],[1,0],[1,1]]}`), zoneSite, []string{"night"})
	if rec.Code != 400 {
		t.Fatalf("mismatched id must be 400, got %d", rec.Code)
	}
}

const doorBody = `{"id":"gate-a","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,0.8],"b":[2,0.8]},"inside_point":[1,2]}`

func TestFloorDoorCRUDAndDefaults(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	rec := httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, doorBody), zoneSite, nil)
	if rec.Code != 201 || !strings.Contains(rec.Body.String(), `"loiter_sec":10`) || !strings.Contains(rec.Body.String(), `"tailgate_window_sec":1.5`) {
		t.Fatalf("create with worker defaults: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, doorBody), zoneSite, nil)
	if rec.Code != 409 {
		t.Fatalf("duplicate door must be 409, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, []string{"gate-a"})
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"inside_point":[1,2]`) {
		t.Fatalf("get door: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneOperatorReq(http.MethodPost, doorBody), zoneSite, nil)
	if rec.Code != 403 {
		t.Fatalf("operator create must be 403, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodDelete, ""), zoneSite, []string{"gate-a"})
	if rec.Code != 200 || len(f.doors) != 0 {
		t.Fatalf("delete door: %d", rec.Code)
	}
}

func TestFloorDoorValidation(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = newFakeFloorPlan()
	for _, bad := range []string{
		`{"id":"d","outer_line":{"a":[0,0],"b":[0,0]},"inner_line":{"a":[0,1],"b":[2,1]},"inside_point":[1,2]}`, // zero-length outer line
		`{"id":"d","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,1],"b":[2,1]},"inside_point":[1,2],"loiter_sec":-1}`,
		`{"id":"d","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,1],"b":[2,1]},"inside_point":[1,2],"tailgate_window_sec":-0.5}`,
	} {
		rec := httptest.NewRecorder()
		s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, bad), zoneSite, nil)
		if rec.Code != 400 {
			t.Fatalf("bad door accepted (%d): %s", rec.Code, bad)
		}
	}
}

const calibBody = `{"correspondences":[{"image":[0,0],"floor":[0,0]},{"image":[100,0],"floor":[5,0]},{"image":[100,80],"floor":[5,4]},{"image":[0,80],"floor":[0,4]}]}`

func TestCameraCalibrationLifecycle(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	rec := httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, "cam1")
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"calibration":null`) {
		t.Fatalf("unset calibration must be null: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneOperatorReq(http.MethodPut, calibBody), zoneSite, "cam1")
	if rec.Code != 403 {
		t.Fatalf("operator set must be 403, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneAdminReq(http.MethodPut, calibBody), zoneSite, "cam1")
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"camera_id":"cam1"`) {
		t.Fatalf("set calibration: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, "cam1")
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"floor":[5,4]`) {
		t.Fatalf("get calibration: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneAdminReq(http.MethodPut, calibBody), zoneSite, "ghost")
	if rec.Code != 404 {
		t.Fatalf("unknown camera must be 404, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneAdminReq(http.MethodDelete, ""), zoneSite, "cam1")
	if rec.Code != 200 || len(f.cals) != 0 {
		t.Fatalf("delete calibration: %d", rec.Code)
	}
}

func TestCameraCalibrationValidation(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = newFakeFloorPlan()
	for _, bad := range []string{
		`{"correspondences":[{"image":[0,0],"floor":[0,0]},{"image":[100,0],"floor":[5,0]},{"image":[0,80],"floor":[0,4]}]}`,                                   // only 3
		`{"correspondences":[{"image":[0,0],"floor":[0,0]},{"image":[50,0],"floor":[2,0]},{"image":[100,0],"floor":[5,0]},{"image":[150,0],"floor":[7,0]}]}`,   // collinear
		`{"correspondences":[{"image":[0,0],"floor":[0,0]},{"image":[0,0],"floor":[0,0]},{"image":[0,0],"floor":[0,0]},{"image":[0,0],"floor":[0,0]}]}`,        // identical
		`{"correspondences":[{"image":[-1,0],"floor":[0,0]},{"image":[100,0],"floor":[5,0]},{"image":[100,80],"floor":[5,4]},{"image":[0,80],"floor":[0,4]}]}`, // negative pixel
	} {
		rec := httptest.NewRecorder()
		s.handleCameraCalibration(rec, zoneAdminReq(http.MethodPut, bad), zoneSite, "cam1")
		if rec.Code != 400 {
			t.Fatalf("bad calibration accepted (%d): %s", rec.Code, bad)
		}
	}
}

func TestFloorDoorNameRoundTrip(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	named := `{"id":"gate-a","name":"Main gate","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,0.8],"b":[2,0.8]},"inside_point":[1,2]}`
	rec := httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, named), zoneSite, nil)
	if rec.Code != 201 || !strings.Contains(rec.Body.String(), `"name":"Main gate"`) {
		t.Fatalf("create with name: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, []string{"gate-a"})
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"name":"Main gate"`) {
		t.Fatalf("get must return the stored name: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"name":"Main gate"`) {
		t.Fatalf("list must return the stored name: %d %s", rec.Code, rec.Body.String())
	}
	renamed := `{"name":"North gate","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,0.8],"b":[2,0.8]},"inside_point":[1,2]}`
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPut, renamed), zoneSite, []string{"gate-a"})
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"name":"North gate"`) || f.doors["gate-a"].Name != "North gate" {
		t.Fatalf("put must replace the name: %d %s", rec.Code, rec.Body.String())
	}
	// No name is a valid door: the name comes back empty and the UI falls
	// back to the id.
	unnamed := `{"id":"gate-b","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,0.8],"b":[2,0.8]},"inside_point":[1,2]}`
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, unnamed), zoneSite, nil)
	if rec.Code != 201 || !strings.Contains(rec.Body.String(), `"name":""`) {
		t.Fatalf("unnamed door: %d %s", rec.Code, rec.Body.String())
	}
	for _, bad := range []string{
		`{"id":"d2","name":"` + strings.Repeat("a", 201) + `","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,1],"b":[2,1]},"inside_point":[1,2]}`, // too long
		`{"id":"d2","name":"gate <script>","outer_line":{"a":[0,0],"b":[2,0]},"inner_line":{"a":[0,1],"b":[2,1]},"inside_point":[1,2]}`,                    // not plain text
	} {
		rec = httptest.NewRecorder()
		s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, bad), zoneSite, nil)
		if rec.Code != 400 {
			t.Fatalf("bad door name accepted (%d): %s", rec.Code, bad)
		}
	}
}

type calibrationResponse struct {
	Calibration *struct {
		CameraID        string         `json:"camera_id"`
		Correspondences []struct{}     `json:"correspondences"`
		Homography      *[3][3]float64 `json:"homography"`
		Reprojection    *struct {
			RMSM   float64 `json:"rms_m"`
			MaxM   float64 `json:"max_m"`
			Points int     `json:"points"`
		} `json:"reprojection"`
	} `json:"calibration"`
}

func TestCameraCalibrationReportsHomography(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	// calibBody is an exact 0.05 scale (100 px -> 5 m, 80 px -> 4 m), so
	// the server must report that homography with zero reprojection error.
	for _, method := range []string{http.MethodPut, http.MethodGet} {
		rec := httptest.NewRecorder()
		if method == http.MethodPut {
			s.handleCameraCalibration(rec, zoneAdminReq(method, calibBody), zoneSite, "cam1")
		} else {
			s.handleCameraCalibration(rec, zoneOperatorReq(method, ""), zoneSite, "cam1")
		}
		if rec.Code != 200 {
			t.Fatalf("%s calibration: %d %s", method, rec.Code, rec.Body.String())
		}
		var resp calibrationResponse
		if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
			t.Fatalf("%s calibration: undecodable response: %v", method, err)
		}
		cal := resp.Calibration
		if cal == nil || cal.Homography == nil || cal.Reprojection == nil {
			t.Fatalf("%s calibration must carry homography and reprojection: %s", method, rec.Body.String())
		}
		want := [3][3]float64{{0.05, 0, 0}, {0, 0.05, 0}, {0, 0, 1}}
		for i := 0; i < 3; i++ {
			for j := 0; j < 3; j++ {
				if math.Abs(cal.Homography[i][j]-want[i][j]) > 1e-9 {
					t.Fatalf("%s calibration H[%d][%d] = %v, want %v", method, i, j, cal.Homography[i][j], want[i][j])
				}
			}
		}
		if cal.Reprojection.Points != 4 || cal.Reprojection.RMSM > 1e-9 || cal.Reprojection.MaxM > 1e-9 {
			t.Fatalf("%s calibration reprojection = %+v, want 4 points with ~0 error", method, cal.Reprojection)
		}
	}
}

func TestCameraCalibrationDegenerateStoredHasNullGeometry(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	// Stored rows the write path would refuse today (too few points,
	// collinear points) must still be served — with null geometry, not an
	// error — so an operator can open and repair them.
	f.cals["few"] = ports.CameraCalibration{CameraID: "few", Correspondences: []ports.FloorCorrespondence{
		{Image: ports.FloorPoint{X: 0, Y: 0}, Floor: ports.FloorPoint{X: 0, Y: 0}},
		{Image: ports.FloorPoint{X: 100, Y: 0}, Floor: ports.FloorPoint{X: 5, Y: 0}},
		{Image: ports.FloorPoint{X: 0, Y: 80}, Floor: ports.FloorPoint{X: 0, Y: 4}},
	}}
	f.cals["flat"] = ports.CameraCalibration{CameraID: "flat", Correspondences: []ports.FloorCorrespondence{
		{Image: ports.FloorPoint{X: 0, Y: 0}, Floor: ports.FloorPoint{X: 0, Y: 0}},
		{Image: ports.FloorPoint{X: 50, Y: 0}, Floor: ports.FloorPoint{X: 2, Y: 0}},
		{Image: ports.FloorPoint{X: 100, Y: 0}, Floor: ports.FloorPoint{X: 5, Y: 0}},
		{Image: ports.FloorPoint{X: 150, Y: 0}, Floor: ports.FloorPoint{X: 7, Y: 0}},
	}}
	for _, cam := range []string{"few", "flat"} {
		rec := httptest.NewRecorder()
		s.handleCameraCalibration(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, cam)
		if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"homography":null`) ||
			!strings.Contains(rec.Body.String(), `"reprojection":null`) ||
			!strings.Contains(rec.Body.String(), `"correspondences":[`) {
			t.Fatalf("degenerate stored calibration %s must serve null geometry: %d %s", cam, rec.Code, rec.Body.String())
		}
	}
}

func TestZoneV2HandlersUnavailableWithoutStore(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	rec := httptest.NewRecorder()
	s.handleFloorZones(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, nil)
	if rec.Code != 503 {
		t.Fatalf("zones without store must be 503, got %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	s.handleCameraCalibration(rec, zoneOperatorReq(http.MethodGet, ""), zoneSite, "cam1")
	if rec.Code != 503 {
		t.Fatalf("calibration without store must be 503, got %d", rec.Code)
	}
}
