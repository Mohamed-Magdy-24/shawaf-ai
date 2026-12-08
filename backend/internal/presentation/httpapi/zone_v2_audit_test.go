package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Zone Engine v2 writes redefine safety geometry (where smoking is
// forbidden, which doors count entries, how cameras map to the floor), so
// every mutation must land in the platform audit log with its admin actor —
// the same trail camera and account changes already leave.

type fakeAuditStore struct{ entries []ports.AuditEntry }

func (f *fakeAuditStore) AppendAudit(_ context.Context, e ports.AuditEntry) error {
	f.entries = append(f.entries, e)
	return nil
}

func (f *fakeAuditStore) Ping(context.Context) error { return nil }

func (f *fakeAuditStore) actions() []string {
	out := make([]string, 0, len(f.entries))
	for _, e := range f.entries {
		out = append(out, e.Action)
	}
	return out
}

func TestFloorPlanWritesAreAudited(t *testing.T) {
	f := newFakeFloorPlan()
	audit := &fakeAuditStore{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	s.audit = audit

	call := func(fn func(*httptest.ResponseRecorder), want int) {
		t.Helper()
		rec := httptest.NewRecorder()
		fn(rec)
		if rec.Code != want {
			t.Fatalf("want %d, got %d %s", want, rec.Code, rec.Body.String())
		}
	}

	call(func(rec *httptest.ResponseRecorder) {
		s.handleFloorZones(rec, zoneAdminReq(http.MethodPost, zoneBody), zoneSite, nil)
	}, 201)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleFloorZones(rec, zoneAdminReq(http.MethodPut, zoneBody), zoneSite, []string{"smoking-1"})
	}, 200)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleFloorZones(rec, zoneAdminReq(http.MethodDelete, ""), zoneSite, []string{"smoking-1"})
	}, 200)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, doorBody), zoneSite, nil)
	}, 201)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleFloorDoors(rec, zoneAdminReq(http.MethodPut, doorBody), zoneSite, []string{"gate-a"})
	}, 200)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleFloorDoors(rec, zoneAdminReq(http.MethodDelete, ""), zoneSite, []string{"gate-a"})
	}, 200)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleCameraCalibration(rec, zoneAdminReq(http.MethodPut, calibBody), zoneSite, "cam1")
	}, 200)
	call(func(rec *httptest.ResponseRecorder) {
		s.handleCameraCalibration(rec, zoneAdminReq(http.MethodDelete, ""), zoneSite, "cam1")
	}, 200)

	want := []string{
		"FLOOR_ZONE_CREATED", "FLOOR_ZONE_UPDATED", "FLOOR_ZONE_DELETED",
		"FLOOR_DOOR_CREATED", "FLOOR_DOOR_UPDATED", "FLOOR_DOOR_DELETED",
		"CAMERA_CALIBRATION_SET", "CAMERA_CALIBRATION_CLEARED",
	}
	got := audit.actions()
	if len(got) != len(want) {
		t.Fatalf("every floor-plan write must be audited: want %v, got %v", want, got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("audit action %d: want %s, got %s (all: %v)", i, want[i], got[i], got)
		}
	}
	for _, e := range audit.entries {
		if e.SiteID == nil || *e.SiteID != zoneSite || e.ActorLabel == "" {
			t.Fatalf("audit entry must carry the site and an actor: %+v", e)
		}
		if !strings.Contains(string(e.DetailsJSON), `"operator"`) {
			t.Fatalf("audit entry must name the operator: %s", e.DetailsJSON)
		}
	}
}

func TestFloorPlanFailedWritesAreNotAudited(t *testing.T) {
	f := newFakeFloorPlan()
	audit := &fakeAuditStore{}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f
	s.audit = audit

	// A refused write (operator role) leaves no audit entry.
	rec := httptest.NewRecorder()
	s.handleFloorZones(rec, zoneOperatorReq(http.MethodPost, zoneBody), zoneSite, nil)
	if rec.Code != 403 {
		t.Fatalf("operator create must be 403, got %d", rec.Code)
	}
	// A rejected write (invalid body) leaves no audit entry.
	rec = httptest.NewRecorder()
	s.handleFloorZones(rec, zoneAdminReq(http.MethodPost, `{"id":"x"}`), zoneSite, nil)
	if rec.Code != 400 {
		t.Fatalf("invalid zone must be 400, got %d", rec.Code)
	}
	if len(audit.entries) != 0 {
		t.Fatalf("failed writes must not be audited, got %v", audit.actions())
	}
}
