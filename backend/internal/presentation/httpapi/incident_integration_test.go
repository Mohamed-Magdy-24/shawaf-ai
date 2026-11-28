package httpapi

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func TestIncidentStoreValidatesAndServesCombinedClip(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	db := getTestDB(t)
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-signing-key-not-a-user-credential")
	dir := t.TempDir()
	s.SetEvidenceDir(dir)
	site, other := uuid.NewString(), uuid.NewString()
	for i, id := range []string{site, other} {
		if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'inc-test','test','UTC')`, id, "N"+id[:7]+string(rune('a'+i))); err != nil {
			t.Skipf("cannot create a test site with this DB role: %v", err)
		}
		defer db.Exec(`DELETE FROM sites WHERE id=$1`, id)
	}
	seed := func(siteID, q string, args ...interface{}) {
		tx, _ := db.Begin()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, siteID)
		if _, err := tx.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
		tx.Commit()
	}
	seed(site, `INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'camA','Gate','enc:x'),($1,'camB','Dock','enc:x')`, site)
	seed(other, `INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'camOther','Other','enc:x')`, other)
	seed(site, `INSERT INTO employees(site_id, employee_id, full_name, department) VALUES($1,'EMP9','Ines Test','Ops')`, site)
	vid := uuid.NewString()
	seed(site, `INSERT INTO violations(id, site_id, camera_id, type, snapshot_path) VALUES($2,$1,'camA','RESTRICTED_ZONE','x')`, site, vid)

	incID := uuid.NewString()
	now := float64(time.Now().Unix())
	clip := site + "/incidents/" + incID + "/incident.mp4"
	mk := func(id, emp, clipRel string, cams ...string) workerIncident {
		in := workerIncident{ID: id, MatchScore: 0.62, StartedAt: now - 20, EndedAt: now + 5, EndReason: "identified", Cameras: cams, ClipRel: clipRel}
		if emp != "" {
			in.EmployeeID = &emp
			ts := now - 10
			in.Identified = &ts
		}
		for _, c := range cams {
			in.Sightings = append(in.Sightings, struct {
				CameraID  string  `json:"camera_id"`
				FirstSeen float64 `json:"first_seen"`
				LastSeen  float64 `json:"last_seen"`
			}{c, now - 20, now})
		}
		return in
	}
	ctx := context.Background()

	// Face matching is OFF by default: the name claim is dropped, the incident is still stored anonymously.
	if err := s.storeIncident(ctx, site, mk(incID, "EMP9", clip, "camA", "camB", "camOther")); err != nil {
		t.Fatal(err)
	}
	var emp *string
	var cams string
	var cp string
	tx, _ := db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	tx.QueryRow(`SELECT employee_id, array_to_string(cameras, ','), clip_path FROM incidents WHERE id=$1`, incID).Scan(&emp, &cams, &cp)
	var linked int
	tx.QueryRow(`SELECT count(*) FROM violations WHERE incident_id=$1`, incID).Scan(&linked)
	tx.Commit()
	if emp != nil || cams != "camA,camB" || cp != clip || linked != 1 {
		t.Fatalf("switch off: want anonymous, other-site camera dropped, violation linked: emp=%v cams=%q clip=%q linked=%d", emp, cams, cp, linked)
	}

	// Switch on: the same claim is kept for a real employee and written onto the linked violation.
	seed(site, `INSERT INTO site_identity_settings(site_id, face_matching) VALUES($1,true)`, site)
	id2 := uuid.NewString()
	seed(site, `UPDATE violations SET incident_id=NULL WHERE site_id=$1`, site)
	if err := s.storeIncident(ctx, site, mk(id2, "EMP9", site+"/incidents/"+id2+"/incident.mp4", "camA")); err != nil {
		t.Fatal(err)
	}
	tx, _ = db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	var person *string
	tx.QueryRow(`SELECT employee_id FROM incidents WHERE id=$1`, id2).Scan(&emp)
	tx.QueryRow(`SELECT person_id FROM violations WHERE id=$1`, vid).Scan(&person)
	tx.Commit()
	if emp == nil || *emp != "EMP9" || person == nil || *person != "EMP9" {
		t.Fatalf("switch on: lead should be stored: emp=%v person=%v", emp, person)
	}

	// A clip path that points elsewhere is not stored.
	id3 := uuid.NewString()
	_ = s.storeIncident(ctx, site, mk(id3, "", "../../etc/passwd", "camA"))
	tx, _ = db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	tx.QueryRow(`SELECT clip_path FROM incidents WHERE id=$1`, id3).Scan(&cp)
	tx.Commit()
	if cp != "" {
		t.Fatalf("bad clip path must be dropped, got %q", cp)
	}

	// API: list, detail, clip, and site isolation.
	if err := os.MkdirAll(filepath.Join(dir, site, "incidents", id2), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, site, "incidents", id2, "incident.mp4"), []byte("mp4bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	get := func(siteID, path string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("GET", "/"+path, bytes.NewReader(nil))
		w := httptest.NewRecorder()
		s.handleIncidents(w, r, siteID, strings.Split(path, "/"))
		return w
	}
	base := "api/v1/sites/" + site + "/journeys"
	w := get(site, base)
	var list struct{ Incidents []incidentView }
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &list) != nil || len(list.Incidents) != 3 {
		t.Fatalf("list: %d %s", w.Code, w.Body.String())
	}
	w = get(site, base+"/"+id2)
	var d incidentView
	json.Unmarshal(w.Body.Bytes(), &d)
	if w.Code != 200 || d.EmployeeName == nil || *d.EmployeeName != "Ines Test" || len(d.Journey) != 1 || len(d.Violations) != 1 || !d.HasClip {
		t.Fatalf("detail wrong: %d %s", w.Code, w.Body.String())
	}
	if w = get(site, base+"/"+id2+"/clip"); w.Code != 200 || w.Body.String() != "mp4bytes" || w.Header().Get("Content-Type") != "video/mp4" {
		t.Fatalf("clip: %d %q", w.Code, w.Body.String())
	}
	if w = get(other, "api/v1/sites/"+other+"/journeys/"+id2); w.Code != http.StatusNotFound {
		t.Fatalf("another site must not see the incident: %d", w.Code)
	}
	if w = get(other, "api/v1/sites/"+other+"/journeys/"+id2+"/clip"); w.Code != http.StatusNotFound {
		t.Fatalf("another site must not get the clip: %d", w.Code)
	}
}

func TestLateIdentificationFillsTheIncidentAndKeepsThePhotoOnlyAsCiphertext(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	db := getTestDB(t)
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-signing-key-not-a-user-credential")
	s.SetEvidenceDir(t.TempDir())
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'Plant One','test','UTC')`, site, "L"+site[:7]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	seed := func(q string, args ...interface{}) {
		tx, _ := db.Begin()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
		if _, err := tx.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
		tx.Commit()
	}
	seed(`INSERT INTO cameras (site_id,camera_id,name,rtsp_sub_url) VALUES ($1,'camA','Gate','enc:x')`, site)
	seed(`INSERT INTO employees(site_id, employee_id, full_name, department) VALUES($1,'EMP9','Ines Test','Ops')`, site)
	seed(`INSERT INTO site_identity_settings(site_id, face_matching) VALUES($1,true)`, site)
	vid, id := uuid.NewString(), uuid.NewString()
	seed(`INSERT INTO violations(id, site_id, camera_id, type, snapshot_path) VALUES($2,$1,'camA','RESTRICTED_ZONE','x')`, site, vid)
	now := float64(time.Now().Unix())
	ctx := context.Background()

	// The safety stop fired with nobody identified: stored anonymous, linked to the violation.
	if err := s.storeIncident(ctx, site, workerIncident{ID: id, StartedAt: now - 3700, EndedAt: now + 5, EndReason: "hard_cap", Cameras: []string{"camA"}}); err != nil {
		t.Fatal(err)
	}
	read := func() (emp *string, person *string, sealed []byte) {
		tx, _ := db.Begin()
		defer tx.Commit()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
		tx.QueryRow(`SELECT employee_id, identity_photo_sealed FROM incidents WHERE id=$1`, id).Scan(&emp, &sealed)
		tx.QueryRow(`SELECT person_id FROM violations WHERE id=$1`, vid).Scan(&person)
		return
	}
	if emp, person, _ := read(); emp != nil || person != nil {
		t.Fatalf("must start unidentified: %v %v", emp, person)
	}

	// Identified later: the incident, the violation and the sealed photo are filled in.
	jpeg := []byte("\xff\xd8not-really-a-photo")
	ts := now
	emp9 := "EMP9"
	late := workerIncident{ID: id, EmployeeID: &emp9, Identified: &ts, MatchScore: 0.7, LateIdentification: true, IdentityPhoto: base64.StdEncoding.EncodeToString(jpeg)}
	if err := s.storeIncident(ctx, site, late); err != nil {
		t.Fatal(err)
	}
	emp, person, sealed := read()
	if emp == nil || *emp != "EMP9" || person == nil || *person != "EMP9" {
		t.Fatalf("late identity not recorded: %v %v", emp, person)
	}
	if len(sealed) == 0 || bytes.Contains(sealed, jpeg) {
		t.Fatal("the photo must be stored, and only as ciphertext")
	}
	v, _ := s.photoSeal()
	if plain, err := v.Open(sealed, identityPhotoAAD(site, id)); err != nil || !bytes.Equal(plain, jpeg) {
		t.Fatalf("round trip failed: %v", err)
	}
	if _, err := v.Open(sealed, identityPhotoAAD(site, uuid.NewString())); err == nil {
		t.Fatal("ciphertext must be bound to its incident")
	}

	// A second report cannot overwrite who was identified.
	other := "EMP-OTHER"
	late.EmployeeID = &other
	_ = s.storeIncident(ctx, site, late)
	if emp, _, _ := read(); emp == nil || *emp != "EMP9" {
		t.Fatalf("identity was overwritten: %v", emp)
	}
}
