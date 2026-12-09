package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/xuri/excelize/v2"
)

// fakePersonRegistry mirrors the store contract in memory, including the
// site scoping, the duplicate-business-id refusal, first-attribution
// semantics at the handler layer, and the report's registry-join rule
// (a violation counts as a person's only when its person_id names an
// enrolled business id in the same site).
type fakePersonRegistry struct {
	knownSites map[string]bool
	persons    map[string]ports.Person // site|registry id
	photos     map[string]fakePersonPhoto
	violations map[string]*fakeViolation
	episodes   map[string]ports.DwellEpisode // episode id
	embeddings map[string]string             // site|registry id -> sealed embedding
}

type fakePersonPhoto struct {
	siteID, personID string
	sealed           []byte
	mime             string
	sha              string
}

type fakeViolation struct {
	attr      ports.ViolationAttribution
	vtype     string
	createdAt time.Time
}

func newFakePersonRegistry(sites ...string) *fakePersonRegistry {
	f := &fakePersonRegistry{
		knownSites: map[string]bool{},
		persons:    map[string]ports.Person{},
		photos:     map[string]fakePersonPhoto{},
		violations: map[string]*fakeViolation{},
		episodes:   map[string]ports.DwellEpisode{},
		embeddings: map[string]string{},
	}
	for _, s := range sites {
		f.knownSites[s] = true
	}
	return f
}

func (f *fakePersonRegistry) CreateRegistryPerson(_ context.Context, siteID string, p ports.Person, embeddingEnc string) (ports.Person, error) {
	if !f.knownSites[siteID] {
		return ports.Person{}, ports.ErrNotFound
	}
	for _, existing := range f.persons {
		if existing.SiteID == siteID && existing.BusinessID == p.BusinessID {
			return ports.Person{}, ports.ErrPersonExists
		}
	}
	p.ID = uuid.NewString()
	p.SiteID = siteID
	p.HasEmbedding = embeddingEnc != ""
	p.CreatedAt = time.Now().UTC()
	p.UpdatedAt = p.CreatedAt
	f.persons[siteID+"|"+p.ID] = p
	if embeddingEnc != "" {
		f.embeddings[siteID+"|"+p.ID] = embeddingEnc
	}
	return p, nil
}

// withCount mirrors the store's person reads: the attributed-violation
// count for the person's business id in their site.
func (f *fakePersonRegistry) withCount(p ports.Person) ports.Person {
	n := 0
	for _, v := range f.violations {
		if v.attr.SiteID == p.SiteID && v.attr.PersonID == p.BusinessID && p.BusinessID != "" {
			n++
		}
	}
	p.ViolationCount = n
	return p
}

func (f *fakePersonRegistry) ListRegistryPersons(_ context.Context, siteID string) ([]ports.Person, error) {
	out := []ports.Person{}
	for _, p := range f.persons {
		if p.SiteID == siteID {
			out = append(out, f.withCount(p))
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].FullName < out[j].FullName })
	return out, nil
}

func (f *fakePersonRegistry) FindRegistryPerson(_ context.Context, siteID, personID string) (ports.Person, error) {
	p, ok := f.persons[siteID+"|"+personID]
	if !ok {
		return ports.Person{}, ports.ErrNotFound
	}
	return f.withCount(p), nil
}

func (f *fakePersonRegistry) FindRegistryPersonByBusinessID(_ context.Context, siteID, businessID string) (ports.Person, error) {
	for _, p := range f.persons {
		if p.SiteID == siteID && p.BusinessID == businessID {
			return p, nil
		}
	}
	return ports.Person{}, ports.ErrNotFound
}

func (f *fakePersonRegistry) UpdateRegistryPerson(_ context.Context, siteID, personID string, fullName *string, embeddingEnc *string) (ports.Person, error) {
	p, ok := f.persons[siteID+"|"+personID]
	if !ok {
		return ports.Person{}, ports.ErrNotFound
	}
	if fullName != nil {
		p.FullName = *fullName
	}
	if embeddingEnc != nil {
		p.HasEmbedding = *embeddingEnc != ""
		if *embeddingEnc != "" {
			f.embeddings[siteID+"|"+personID] = *embeddingEnc
		} else {
			delete(f.embeddings, siteID+"|"+personID)
		}
	}
	p.UpdatedAt = time.Now().UTC()
	f.persons[siteID+"|"+personID] = p
	return p, nil
}

func (f *fakePersonRegistry) SavePersonPhoto(_ context.Context, siteID, personID string, sealed []byte, mimeType, sha256Hex string, byteSize int, createdBy string) (string, error) {
	p, ok := f.persons[siteID+"|"+personID]
	if !ok {
		return "", ports.ErrNotFound
	}
	for id, ph := range f.photos {
		if ph.siteID == siteID && ph.personID == personID && ph.sha == sha256Hex {
			return id, nil
		}
	}
	id := uuid.NewString()
	f.photos[id] = fakePersonPhoto{siteID: siteID, personID: personID, sealed: sealed, mime: mimeType, sha: sha256Hex}
	p.PhotoID = id
	f.persons[siteID+"|"+personID] = p
	return id, nil
}

func (f *fakePersonRegistry) OpenPersonPhoto(_ context.Context, siteID, personID, photoID string) ([]byte, string, error) {
	p, ok := f.persons[siteID+"|"+personID]
	if !ok || p.PhotoID != photoID {
		return nil, "", ports.ErrNotFound
	}
	ph, ok := f.photos[photoID]
	if !ok {
		return nil, "", ports.ErrNotFound
	}
	return ph.sealed, ph.mime, nil
}

func (f *fakePersonRegistry) FindViolationAttribution(_ context.Context, siteID, violationID string) (ports.ViolationAttribution, error) {
	v, ok := f.violations[siteID+"|"+violationID]
	if !ok {
		return ports.ViolationAttribution{}, ports.ErrNotFound
	}
	return v.attr, nil
}

func (f *fakePersonRegistry) SetViolationAttribution(_ context.Context, siteID, violationID, businessID, source string, confidence *float64) error {
	v, ok := f.violations[siteID+"|"+violationID]
	if !ok {
		return ports.ErrNotFound
	}
	v.attr.PersonID = businessID
	v.attr.MatchSource = source
	v.attr.MatchConfidence = confidence
	return nil
}

func (f *fakePersonRegistry) ClearViolationAttribution(_ context.Context, siteID, violationID string) error {
	v, ok := f.violations[siteID+"|"+violationID]
	if !ok {
		return ports.ErrNotFound
	}
	v.attr.PersonID = ""
	v.attr.MatchSource = ""
	v.attr.MatchConfidence = nil
	return nil
}

func (f *fakePersonRegistry) RecordDwellEpisode(_ context.Context, siteID string, ep ports.DwellEpisode) error {
	if !f.knownSites[siteID] {
		return ports.ErrNotFound
	}
	if ep.PersonID != "" {
		if _, err := f.FindRegistryPersonByBusinessID(context.Background(), siteID, ep.PersonID); err != nil {
			return err
		}
	}
	if _, exists := f.episodes[ep.ID]; exists {
		return nil
	}
	ep.SiteID = siteID
	ep.DurationSec = int(ep.ExitedAt.Sub(ep.EnteredAt).Seconds())
	f.episodes[ep.ID] = ep
	return nil
}

func (f *fakePersonRegistry) AttributeDwellCluster(_ context.Context, siteID, clusterRef, businessID string) (int, error) {
	moved := 0
	for id, ep := range f.episodes {
		if ep.SiteID == siteID && ep.ClusterRef == clusterRef && ep.PersonID == "" {
			ep.PersonID = businessID
			f.episodes[id] = ep
			moved++
		}
	}
	return moved, nil
}

func (f *fakePersonRegistry) MonthlyPersonReport(_ context.Context, siteID string, from, to time.Time) (ports.MonthlyPersonReport, error) {
	rep := ports.MonthlyPersonReport{SiteID: siteID, From: from, To: to,
		Persons: []ports.PersonMonthRow{}, UnknownByType: map[string]int{}, UnknownDwell: []ports.UnknownDwellCluster{}}
	names := map[string]string{}
	registryIDs := map[string]string{}
	photoIDs := map[string]string{}
	for _, p := range f.persons {
		if p.SiteID == siteID {
			names[p.BusinessID] = p.FullName
			registryIDs[p.BusinessID] = p.ID
			photoIDs[p.BusinessID] = p.PhotoID
		}
	}
	byPerson := map[string]*ports.PersonMonthRow{}
	for _, v := range f.violations {
		if v.attr.SiteID != siteID || v.createdAt.Before(from) || !v.createdAt.Before(to) {
			continue
		}
		name, enrolled := names[v.attr.PersonID]
		if v.attr.PersonID == "" || !enrolled {
			rep.UnknownTotal++
			rep.UnknownByType[v.vtype]++
			continue
		}
		row, ok := byPerson[v.attr.PersonID]
		if !ok {
			row = &ports.PersonMonthRow{PersonID: registryIDs[v.attr.PersonID], PhotoID: photoIDs[v.attr.PersonID], BusinessID: v.attr.PersonID, FullName: name, ByType: map[string]int{}}
			byPerson[v.attr.PersonID] = row
		}
		row.Total++
		row.ByType[v.vtype]++
		at := v.createdAt
		if row.FirstAt == nil || at.Before(*row.FirstAt) {
			row.FirstAt = &at
		}
		if row.LastAt == nil || at.After(*row.LastAt) {
			row.LastAt = &at
		}
	}
	clusters := map[string]*ports.UnknownDwellCluster{}
	for _, ep := range f.episodes {
		if ep.SiteID != siteID || ep.EnteredAt.Before(from) || !ep.EnteredAt.Before(to) {
			continue
		}
		if ep.PersonID != "" {
			row, ok := byPerson[ep.PersonID]
			if !ok {
				row = &ports.PersonMonthRow{PersonID: registryIDs[ep.PersonID], PhotoID: photoIDs[ep.PersonID], BusinessID: ep.PersonID, FullName: names[ep.PersonID], ByType: map[string]int{}}
				byPerson[ep.PersonID] = row
			}
			row.DwellVisits++
			row.DwellTotalSec += int64(ep.DurationSec)
			if ep.OverThreshold {
				row.DwellOverThreshold++
			}
			if int64(ep.DurationSec) > row.DwellLongestSec {
				row.DwellLongestSec = int64(ep.DurationSec)
			}
			continue
		}
		c, ok := clusters[ep.ClusterRef]
		if !ok {
			c = &ports.UnknownDwellCluster{ClusterRef: ep.ClusterRef}
			clusters[ep.ClusterRef] = c
		}
		c.Visits++
		c.TotalSec += int64(ep.DurationSec)
		if ep.OverThreshold {
			c.OverThreshold++
		}
		if int64(ep.DurationSec) > c.LongestSec {
			c.LongestSec = int64(ep.DurationSec)
		}
	}
	for _, row := range byPerson {
		rep.Persons = append(rep.Persons, *row)
	}
	for _, c := range clusters {
		rep.UnknownDwell = append(rep.UnknownDwell, *c)
	}
	sort.Slice(rep.Persons, func(i, j int) bool {
		if rep.Persons[i].Total != rep.Persons[j].Total {
			return rep.Persons[i].Total > rep.Persons[j].Total
		}
		return rep.Persons[i].FullName < rep.Persons[j].FullName
	})
	return rep, nil
}

// seedViolation adds one violation to the fake in the shape the report
// and attribution handlers consume.
func (f *fakePersonRegistry) seedViolation(siteID, violationID, vtype string, at time.Time, snapshotPath string) {
	f.violations[siteID+"|"+violationID] = &fakeViolation{
		attr:      ports.ViolationAttribution{ID: violationID, SiteID: siteID, SnapshotPath: snapshotPath},
		vtype:     vtype,
		createdAt: at,
	}
}

const (
	personSiteA = "33333333-3333-4333-8333-333333333333"
	personSiteB = "44444444-4444-4444-8444-444444444444"
)

func personServer(t *testing.T, f *fakePersonRegistry) *Server {
	t.Helper()
	t.Setenv("EDGED_ENCRYPTION_KEY", "person-test-encryption-key-32bytes!!")
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	if f != nil {
		s.personRegistry = f
	}
	return s
}

func withPersonAdmin(siteIDs ...string) *http.Request {
	r := httptest.NewRequest(http.MethodGet, "/", nil)
	return r.WithContext(context.WithValue(r.Context(), "user_claims",
		&UserClaims{UserID: "root", FullName: "Site Admin", Role: "admin", SiteIDs: siteIDs}))
}

func personParts(path string) []string {
	return strings.Split(strings.Trim(path, "/"), "/")
}

func registryRequest(t *testing.T, s *Server, req *http.Request, path string) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	s.handleSitePersonRegistry(rec, req, personSiteA, personParts(path))
	return rec
}

func jsonBody(t *testing.T, v interface{}) io.Reader {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return bytes.NewReader(raw)
}

func decodeBody(t *testing.T, rec *httptest.ResponseRecorder) map[string]interface{} {
	t.Helper()
	var out map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("response is not JSON: %v (%s)", err, rec.Body.String())
	}
	return out
}

func TestPersonCreateHappyDuplicateAndValidation(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	path := "/api/v1/sites/" + personSiteA + "/person-registry"

	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{
		"business_id": "E-100", "full_name": "Sara Ali",
	}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	created := decodeBody(t, rec)
	if created["business_id"] != "E-100" || created["full_name"] != "Sara Ali" || created["has_embedding"] != false {
		t.Fatalf("create: unexpected body %v", created)
	}
	personID, _ := created["id"].(string)
	if personID == "" {
		t.Fatal("create: no registry id returned")
	}

	// Duplicate business id in the same site: a conflict, never a merge.
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{
		"business_id": "E-100", "full_name": "Someone Else",
	}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusConflict {
		t.Fatalf("duplicate: want 409, got %d", rec.Code)
	}

	// The same business id in another site is a different person.
	f.knownSites[personSiteB] = true
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{
		"business_id": "E-100", "full_name": "Other Site Sara",
	}))
	req = req.WithContext(withOperator(personSiteB).Context())
	rec = httptest.NewRecorder()
	s.handleSitePersonRegistry(rec, req, personSiteB, personParts(path))
	if rec.Code != http.StatusCreated {
		t.Fatalf("other site create: want 201, got %d", rec.Code)
	}

	// Validation: empty name and oversized business id are refused.
	for _, body := range []map[string]interface{}{
		{"business_id": "E-101", "full_name": "  "},
		{"business_id": strings.Repeat("x", 101), "full_name": "Too Long Id"},
		{"business_id": "E-102", "full_name": "Empty Embedding", "face_embedding": []float64{}},
	} {
		req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, body))
		req = req.WithContext(withOperator(personSiteA).Context())
		if rec := registryRequest(t, s, req, path); rec.Code != http.StatusBadRequest {
			t.Fatalf("validation %v: want 400, got %d", body, rec.Code)
		}
	}

	// Cross-site read: the person is invisible from the other site.
	getPath := path + "/" + personID
	req = httptest.NewRequest(http.MethodGet, getPath, nil)
	req = req.WithContext(withOperator(personSiteB).Context())
	rec = httptest.NewRecorder()
	s.handleSitePersonRegistry(rec, req, personSiteB, personParts(getPath))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("cross-site get: want 404, got %d", rec.Code)
	}
}

func TestPersonCreateWithEmbeddingNeverEchoesIt(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	path := "/api/v1/sites/" + personSiteA + "/person-registry"
	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{
		"business_id": "E-200", "full_name": "Omar Adel",
		"face_embedding": []float64{0.125, -0.5, 0.875},
	}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create with embedding: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "face_embedding") || strings.Contains(rec.Body.String(), "0.125") {
		t.Fatalf("the embedding must never be echoed: %s", rec.Body.String())
	}
	if got := decodeBody(t, rec)["has_embedding"]; got != true {
		t.Fatalf("has_embedding: want true, got %v", got)
	}
}

func TestPersonUpdate(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	person, err := f.CreateRegistryPerson(context.Background(), personSiteA,
		ports.Person{BusinessID: "E-300", FullName: "Old Name", EnrolledBy: "op-1"}, "")
	if err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + person.ID

	req := httptest.NewRequest(http.MethodPatch, path, jsonBody(t, map[string]interface{}{"full_name": "New Name"}))
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusOK || decodeBody(t, rec)["full_name"] != "New Name" {
		t.Fatalf("rename: want 200 with new name, got %d (%s)", rec.Code, rec.Body.String())
	}

	req = httptest.NewRequest(http.MethodPatch, path, jsonBody(t, map[string]interface{}{}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusBadRequest {
		t.Fatalf("empty update: want 400, got %d", rec.Code)
	}

	missing := "/api/v1/sites/" + personSiteA + "/person-registry/" + uuid.NewString()
	req = httptest.NewRequest(http.MethodPatch, missing, jsonBody(t, map[string]interface{}{"full_name": "Ghost"}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, missing); rec.Code != http.StatusNotFound {
		t.Fatalf("missing person update: want 404, got %d", rec.Code)
	}
}

// testPhotoPNG renders a real PNG at the vault's minimum usable size.
func testPhotoPNG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 200, 200))
	for y := 0; y < 200; y++ {
		for x := 0; x < 200; x++ {
			img.Set(x, y, color.RGBA{120, 130, 140, 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func photoUploadRequest(t *testing.T, photo []byte) *http.Request {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	fw, err := mw.CreateFormFile("photo", "photo.png")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := fw.Write(photo); err != nil {
		t.Fatal(err)
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/", &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	return req
}

func TestPersonPhotoUploadAndViewAreAdminOnly(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	person, err := f.CreateRegistryPerson(context.Background(), personSiteA,
		ports.Person{BusinessID: "E-400", FullName: "Photo Person", EnrolledBy: "root"}, "")
	if err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + person.ID + "/photo"

	// An operator of the right site still may not add biometric material.
	req := photoUploadRequest(t, testPhotoPNG(t))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusForbidden {
		t.Fatalf("operator upload: want 403, got %d", rec.Code)
	}

	req = photoUploadRequest(t, testPhotoPNG(t))
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusCreated {
		t.Fatalf("admin upload: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	if decodeBody(t, rec)["photo_id"] == nil {
		t.Fatalf("admin upload: no photo id in %s", rec.Body.String())
	}

	// Viewing is admin-only too, and returns a real image.
	req = httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusForbidden {
		t.Fatalf("operator view: want 403, got %d", rec.Code)
	}
	req = httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	rec = registryRequest(t, s, req, path)
	if rec.Code != http.StatusOK || !strings.HasPrefix(rec.Header().Get("Content-Type"), "image/") || rec.Body.Len() == 0 {
		t.Fatalf("admin view: want 200 image, got %d (%q, %d bytes)", rec.Code, rec.Header().Get("Content-Type"), rec.Body.Len())
	}
}

func TestEnrollFromViolation(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	evidenceDir := t.TempDir()
	s.SetEvidenceDir(evidenceDir)
	snapshotRel := personSiteA + "/snap1.png"
	full := filepath.Join(evidenceDir, snapshotRel)
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, testPhotoPNG(t), 0o644); err != nil {
		t.Fatal(err)
	}
	violationID := uuid.NewString()
	f.seedViolation(personSiteA, violationID, "NO_MASK", time.Now().UTC(), snapshotRel)
	path := "/api/v1/sites/" + personSiteA + "/person-registry/enroll-from-violation"
	body := map[string]interface{}{
		"violation_id": violationID, "business_id": "E-500", "full_name": "From Violation",
	}

	// Operators may not create enrollment material.
	req := httptest.NewRequest(http.MethodPost, path, jsonBody(t, body))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusForbidden {
		t.Fatalf("operator enroll-from-violation: want 403, got %d", rec.Code)
	}

	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, body))
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusCreated {
		t.Fatalf("admin enroll-from-violation: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	created := decodeBody(t, rec)
	if created["photo_id"] == nil {
		t.Fatalf("enroll-from-violation: snapshot must become the photo: %s", rec.Body.String())
	}
	attr, err := f.FindViolationAttribution(context.Background(), personSiteA, violationID)
	if err != nil || attr.PersonID != "E-500" || attr.MatchSource != ports.PersonMatchManual {
		t.Fatalf("violation must be manually attributed to the new person: %+v, %v", attr, err)
	}

	// A second enrollment from the now-attributed violation conflicts.
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{
		"violation_id": violationID, "business_id": "E-501", "full_name": "Second",
	}))
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusConflict {
		t.Fatalf("attributed violation: want 409, got %d", rec.Code)
	}

	// A violation without a snapshot cannot seed an enrollment.
	bareID := uuid.NewString()
	f.seedViolation(personSiteA, bareID, "NO_MASK", time.Now().UTC(), "")
	req = httptest.NewRequest(http.MethodPost, path, jsonBody(t, map[string]interface{}{
		"violation_id": bareID, "business_id": "E-502", "full_name": "No Snapshot",
	}))
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusUnprocessableEntity {
		t.Fatalf("snapshot-less violation: want 422, got %d", rec.Code)
	}
}

func TestLinkAndUnlinkViolation(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	ctx := context.Background()
	p1, _ := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-600", FullName: "One"}, "")
	p2, _ := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-601", FullName: "Two"}, "")
	violationID := uuid.NewString()
	f.seedViolation(personSiteA, violationID, "SMOKING", time.Now().UTC(), "")
	linkPath := func(p ports.Person) string {
		return "/api/v1/sites/" + personSiteA + "/person-registry/" + p.ID + "/violations/" + violationID + "/link"
	}
	unlinkPath := func(p ports.Person) string {
		return "/api/v1/sites/" + personSiteA + "/person-registry/" + p.ID + "/violations/" + violationID + "/unlink"
	}
	post := func(path string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodPost, path, nil)
		req = req.WithContext(withOperator(personSiteA).Context())
		return registryRequest(t, s, req, path)
	}

	if rec := post(linkPath(p1)); rec.Code != http.StatusOK || decodeBody(t, rec)["person_id"] != "E-600" {
		t.Fatalf("link: want 200 E-600, got %d (%s)", rec.Code, rec.Body.String())
	}
	if rec := post(linkPath(p1)); rec.Code != http.StatusOK {
		t.Fatalf("repeat link: want 200 no-op, got %d", rec.Code)
	}
	if rec := post(linkPath(p2)); rec.Code != http.StatusConflict {
		t.Fatalf("link to other: want 409, got %d", rec.Code)
	}
	if rec := post(unlinkPath(p2)); rec.Code != http.StatusConflict {
		t.Fatalf("unlink by other: want 409, got %d", rec.Code)
	}
	if rec := post(unlinkPath(p1)); rec.Code != http.StatusOK || decodeBody(t, rec)["person_id"] != nil {
		t.Fatalf("unlink: want 200 cleared, got %d (%s)", rec.Code, rec.Body.String())
	}
	if rec := post(unlinkPath(p1)); rec.Code != http.StatusOK {
		t.Fatalf("repeat unlink: want 200 no-op, got %d", rec.Code)
	}
}

func edgeRequest(body interface{}, siteScope string) *http.Request {
	raw, _ := json.Marshal(body)
	req := httptest.NewRequest(http.MethodPost, "/", bytes.NewReader(raw))
	if siteScope != "" {
		req = req.WithContext(context.WithValue(req.Context(), "worker_site_id", siteScope))
	}
	return req
}

func TestEdgeViolationAttribution(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	ctx := context.Background()
	if _, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-700", FullName: "Matched"}, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-701", FullName: "Other"}, ""); err != nil {
		t.Fatal(err)
	}
	violationID := uuid.NewString()
	f.seedViolation(personSiteA, violationID, "NO_HAIRNET", time.Now().UTC(), "")
	conf := 0.93
	body := map[string]interface{}{
		"site_id": personSiteA, "violation_id": violationID, "person_id": "E-700", "confidence": conf,
	}
	call := func(b interface{}, scope string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		s.handleEdgeViolationAttribution(rec, edgeRequest(b, scope))
		return rec
	}

	if rec := call(body, ""); rec.Code != http.StatusOK || decodeBody(t, rec)["attributed"] != true {
		t.Fatalf("attribution: want 200 attributed, got %d (%s)", rec.Code, rec.Body.String())
	}
	attr, _ := f.FindViolationAttribution(ctx, personSiteA, violationID)
	if attr.MatchSource != ports.PersonMatchAuto || attr.MatchConfidence == nil || *attr.MatchConfidence != conf {
		t.Fatalf("stored attribution wrong: %+v", attr)
	}
	// Same person again: a confidence refresh, still attributed.
	if rec := call(body, ""); rec.Code != http.StatusOK || decodeBody(t, rec)["attributed"] != true {
		t.Fatalf("repeat attribution: want attributed, got %d", rec.Code)
	}
	// A different person never overwrites the first attribution.
	other := map[string]interface{}{
		"site_id": personSiteA, "violation_id": violationID, "person_id": "E-701", "confidence": 0.99,
	}
	if rec := call(other, ""); rec.Code != http.StatusOK || decodeBody(t, rec)["attributed"] != false {
		t.Fatalf("conflicting attribution: want attributed=false, got %d (%s)", rec.Code, rec.Body.String())
	}
	// Unknown person and unknown violation are 404s; bad confidence a 400.
	ghost := map[string]interface{}{
		"site_id": personSiteA, "violation_id": violationID, "person_id": "E-999", "confidence": 0.5,
	}
	if rec := call(ghost, ""); rec.Code != http.StatusNotFound {
		t.Fatalf("unknown person: want 404, got %d", rec.Code)
	}
	bad := map[string]interface{}{
		"site_id": personSiteA, "violation_id": violationID, "person_id": "E-700", "confidence": 1.5,
	}
	if rec := call(bad, ""); rec.Code != http.StatusBadRequest {
		t.Fatalf("confidence > 1: want 400, got %d", rec.Code)
	}
	// A per-site worker token bound elsewhere is refused.
	if rec := call(body, personSiteB); rec.Code != http.StatusForbidden {
		t.Fatalf("cross-site token: want 403, got %d", rec.Code)
	}
}

func TestEdgeDwellEpisode(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	if _, err := f.CreateRegistryPerson(context.Background(), personSiteA, ports.Person{BusinessID: "E-800", FullName: "Dweller"}, ""); err != nil {
		t.Fatal(err)
	}
	entered := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	episode := map[string]interface{}{
		"id": uuid.NewString(), "site_id": personSiteA, "door_id": "bathroom-1",
		"person_id": "E-800", "entered_at": entered.Format(time.RFC3339),
		"exited_at": entered.Add(47 * time.Minute).Format(time.RFC3339), "over_threshold": true,
	}
	call := func(b interface{}) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		s.handleEdgeDwellEpisode(rec, edgeRequest(b, ""))
		return rec
	}
	if rec := call(episode); rec.Code != http.StatusOK {
		t.Fatalf("dwell: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	if rec := call(episode); rec.Code != http.StatusOK {
		t.Fatalf("dwell retry: want 200, got %d", rec.Code)
	}
	if len(f.episodes) != 1 {
		t.Fatalf("dwell retry must store once, got %d episodes", len(f.episodes))
	}
	for _, ep := range f.episodes {
		if ep.DurationSec != 47*60 {
			t.Fatalf("duration must be computed from the timestamps: got %d", ep.DurationSec)
		}
	}

	// Exit before entry, an identity-less episode, an unenrolled person
	// and a >24h episode are all refused.
	badEntry := map[string]interface{}{
		"id": uuid.NewString(), "site_id": personSiteA, "door_id": "bathroom-1",
		"cluster_ref": "cluster-1", "entered_at": entered.Format(time.RFC3339),
		"exited_at": entered.Add(-time.Minute).Format(time.RFC3339),
	}
	if rec := call(badEntry); rec.Code != http.StatusBadRequest {
		t.Fatalf("exit before entry: want 400, got %d", rec.Code)
	}
	anonymous := map[string]interface{}{
		"id": uuid.NewString(), "site_id": personSiteA, "door_id": "bathroom-1",
		"entered_at": entered.Format(time.RFC3339), "exited_at": entered.Add(time.Minute).Format(time.RFC3339),
	}
	if rec := call(anonymous); rec.Code != http.StatusBadRequest {
		t.Fatalf("no person and no cluster: want 400, got %d", rec.Code)
	}
	ghost := map[string]interface{}{
		"id": uuid.NewString(), "site_id": personSiteA, "door_id": "bathroom-1",
		"person_id": "E-999", "entered_at": entered.Format(time.RFC3339),
		"exited_at": entered.Add(time.Minute).Format(time.RFC3339),
	}
	if rec := call(ghost); rec.Code != http.StatusNotFound {
		t.Fatalf("unenrolled person: want 404, got %d", rec.Code)
	}
	stuck := map[string]interface{}{
		"id": uuid.NewString(), "site_id": personSiteA, "door_id": "bathroom-1",
		"cluster_ref": "cluster-9", "entered_at": entered.Format(time.RFC3339),
		"exited_at": entered.Add(25 * time.Hour).Format(time.RFC3339),
	}
	if rec := call(stuck); rec.Code != http.StatusBadRequest {
		t.Fatalf("25h episode: want 400, got %d", rec.Code)
	}
}

func seedMonthlyFixture(t *testing.T, f *fakePersonRegistry) {
	t.Helper()
	ctx := context.Background()
	if _, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-900", FullName: "Repeat Offender"}, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-901", FullName: "One Timer"}, ""); err != nil {
		t.Fatal(err)
	}
	inMonth := func(day, hour int) time.Time { return time.Date(2026, 12, day, hour, 0, 0, 0, time.UTC) }
	mk := func(personID, vtype string, at time.Time) {
		id := uuid.NewString()
		f.seedViolation(personSiteA, id, vtype, at, "")
		if personID != "" {
			if err := f.SetViolationAttribution(ctx, personSiteA, id, personID, ports.PersonMatchManual, nil); err != nil {
				t.Fatal(err)
			}
		}
	}
	mk("E-900", "NO_MASK", inMonth(3, 9))
	mk("E-900", "NO_MASK", inMonth(10, 9))
	mk("E-900", "SMOKING", inMonth(10, 10))
	mk("E-901", "NO_HAIRNET", inMonth(5, 9))
	mk("", "NO_MASK", inMonth(6, 9))                        // unattributed
	mk("E-999", "SMOKING", inMonth(6, 10))                  // names nobody enrolled: still unknown
	mk("E-900", "NO_MASK", inMonth(1, 0).AddDate(0, -1, 0)) // November: outside the window
	ep := func(personID, cluster string, at time.Time, mins int, over bool) {
		ep := ports.DwellEpisode{ID: uuid.NewString(), SiteID: personSiteA, DoorID: "bathroom-1",
			PersonID: personID, ClusterRef: cluster, EnteredAt: at, ExitedAt: at.Add(time.Duration(mins) * time.Minute),
			OverThreshold: over}
		if err := f.RecordDwellEpisode(ctx, personSiteA, ep); err != nil {
			t.Fatal(err)
		}
	}
	ep("E-900", "", inMonth(4, 12), 50, true)
	ep("E-900", "", inMonth(11, 12), 20, false)
	ep("", "cluster-7", inMonth(4, 13), 65, true)
}

func TestMonthlyPersonReport(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	seedMonthlyFixture(t, f)
	path := "/api/v1/sites/" + personSiteA + "/person-reports/monthly?month=2026-12"

	req := httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := httptest.NewRecorder()
	s.handleSitePersonReports(rec, req, personSiteA, personParts("/api/v1/sites/"+personSiteA+"/person-reports/monthly"))
	if rec.Code != http.StatusOK {
		t.Fatalf("report: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	rep := decodeBody(t, rec)
	persons, _ := rep["persons"].([]interface{})
	if len(persons) != 2 {
		t.Fatalf("report: want 2 persons, got %v", rep["persons"])
	}
	first, _ := persons[0].(map[string]interface{})
	if first["business_id"] != "E-900" || first["total"] != float64(3) {
		t.Fatalf("repeat offender must lead the report: %v", first)
	}
	byType, _ := first["by_type"].(map[string]interface{})
	if byType["NO_MASK"] != float64(2) || byType["SMOKING"] != float64(1) {
		t.Fatalf("by_type wrong: %v", byType)
	}
	dwell, _ := first["dwell"].(map[string]interface{})
	if dwell["visits"] != float64(2) || dwell["total_sec"] != float64(70*60) || dwell["over_threshold"] != float64(1) || dwell["longest_sec"] != float64(50*60) {
		t.Fatalf("dwell summary wrong: %v", dwell)
	}
	unknown, _ := rep["unknown"].(map[string]interface{})
	if unknown["total"] != float64(2) {
		t.Fatalf("unknown total: want 2, got %v", unknown)
	}
	unknownDwell, _ := rep["unknown_dwell"].([]interface{})
	if len(unknownDwell) != 1 {
		t.Fatalf("unknown dwell: want 1 cluster, got %v", rep["unknown_dwell"])
	}

	// A missing or malformed month is a 400, never an empty report.
	for _, badPath := range []string{
		"/api/v1/sites/" + personSiteA + "/person-reports/monthly",
		"/api/v1/sites/" + personSiteA + "/person-reports/monthly?month=2026-13",
		"/api/v1/sites/" + personSiteA + "/person-reports/monthly?month=Dec-2026",
	} {
		req := httptest.NewRequest(http.MethodGet, badPath, nil)
		req = req.WithContext(withOperator(personSiteA).Context())
		rec := httptest.NewRecorder()
		s.handleSitePersonReports(rec, req, personSiteA, personParts("/api/v1/sites/"+personSiteA+"/person-reports/monthly"))
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("%s: want 400, got %d", badPath, rec.Code)
		}
	}
}

func TestMonthlyPersonReportExport(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	seedMonthlyFixture(t, f)
	path := "/api/v1/sites/" + personSiteA + "/person-reports/monthly/export?month=2026-12"
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := httptest.NewRecorder()
	s.handleSitePersonReports(rec, req, personSiteA, personParts("/api/v1/sites/"+personSiteA+"/person-reports/monthly/export"))
	if rec.Code != http.StatusOK {
		t.Fatalf("export: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); !strings.Contains(ct, "spreadsheetml") {
		t.Fatalf("export: wrong content type %q", ct)
	}
	xl, err := excelize.OpenReader(bytes.NewReader(rec.Body.Bytes()))
	if err != nil {
		t.Fatalf("export is not a readable workbook: %v", err)
	}
	defer xl.Close()
	for _, sheet := range []string{"Summary", "Violations by type", "Dwell"} {
		if idx, err := xl.GetSheetIndex(sheet); err != nil || idx < 0 {
			t.Fatalf("export: sheet %q missing (idx %d, err %v)", sheet, idx, err)
		}
	}
	rows, err := xl.GetRows("Summary")
	if err != nil || len(rows) != 4 { // header + 2 persons + unknown row
		t.Fatalf("summary sheet: want 4 rows, got %d (%v)", len(rows), err)
	}
	if rows[1][0] != "E-900" || rows[1][2] != "3" {
		t.Fatalf("summary sheet: repeat offender must lead: %v", rows[1])
	}
	if rows[3][1] != "Unknown (not enrolled)" || rows[3][2] != "2" {
		t.Fatalf("summary sheet: unknown row wrong: %v", rows[3])
	}
	dwellRows, err := xl.GetRows("Dwell")
	if err != nil || len(dwellRows) != 3 { // header + E-900 + cluster-7
		t.Fatalf("dwell sheet: want 3 rows, got %d (%v)", len(dwellRows), err)
	}
}
