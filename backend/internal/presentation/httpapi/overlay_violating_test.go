package httpapi

import (
	"context"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type openOnlyStore struct {
	ports.ViolationStore
	open map[string]bool
	err  error
}

func (o openOnlyStore) OpenViolationPersonIDs(context.Context, string) (map[string]bool, error) {
	return o.open, o.err
}

func overlayWith(dets ...map[string]interface{}) map[string]interface{} {
	list := make([]interface{}, len(dets))
	for i, d := range dets {
		list[i] = d
	}
	return map[string]interface{}{"overlay": map[string]interface{}{"detections": list}}
}

func TestIdentifiedPersonIsViolatingOnlyWhileTheirViolationIsOpen(t *testing.T) {
	s := &Server{violations: openOnlyStore{open: map[string]bool{"E1": true}}}
	res := overlayWith(
		map[string]interface{}{"employee_id": "E1", "violating": false}, // open violation elsewhere: red here too
		map[string]interface{}{"employee_id": "E2", "violating": true},  // worker says so, supervisor closed it: not red
		map[string]interface{}{"track_id": 9, "violating": true},        // unidentified: the worker's flag stands
		map[string]interface{}{"track_id": 10, "violating": false})
	s.settleViolatingFlags(context.Background(), "site", res)
	dets := res["overlay"].(map[string]interface{})["detections"].([]interface{})
	want := []bool{true, false, true, false}
	for i, d := range dets {
		if got := d.(map[string]interface{})["violating"]; got != want[i] {
			t.Fatalf("person %d violating=%v want %v", i, got, want[i])
		}
	}
}

func TestViolationLookupFailureNeverMarksIdentifiedPeople(t *testing.T) {
	s := &Server{violations: openOnlyStore{err: context.DeadlineExceeded}}
	res := overlayWith(map[string]interface{}{"employee_id": "E1", "violating": true})
	s.settleViolatingFlags(context.Background(), "site", res)
	d := res["overlay"].(map[string]interface{})["detections"].([]interface{})[0].(map[string]interface{})
	if d["violating"] != false {
		t.Fatalf("lookup failure must not mark: %v", d["violating"])
	}
}

func TestNoOverlayIsLeftAlone(t *testing.T) {
	s := &Server{}
	res := map[string]interface{}{"overlay": nil}
	s.settleViolatingFlags(context.Background(), "site", res)
	if res["overlay"] != nil {
		t.Fatal("overlay must stay null")
	}
}

func TestOpenViolationPersonIDsRealDatabase(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'open-viol','test','UTC')`, site, "O"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,'c1','cam','x')`, site); err != nil {
		t.Skipf("cannot insert camera: %v", err)
	}
	for _, v := range []struct{ person, status string }{{"A", "NEW"}, {"B", "ACKNOWLEDGED"}, {"C", "RESOLVED"}, {"D", "FALSE_POSITIVE"}} {
		if _, err := tx.Exec(`INSERT INTO violations(id, person_id, camera_id, site_id, type, snapshot_path, status, notes, created_at, updated_at)
			VALUES($1,$2,'c1',$3,'ZONE_INTRUSION','x',$4,'',now(),now())`, uuid.NewString(), v.person, site, v.status); err != nil {
			t.Skipf("cannot insert violation: %v", err)
		}
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	got, err := repo.OpenViolationPersonIDs(context.Background(), site)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || !got["A"] || !got["B"] || got["C"] || got["D"] {
		t.Fatalf("only NEW and ACKNOWLEDGED count as open: %v", got)
	}
}
