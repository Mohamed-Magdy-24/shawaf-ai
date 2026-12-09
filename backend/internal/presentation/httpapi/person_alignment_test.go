package httpapi

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"math"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

// The fake's half of the alignment additions: sealed-embedding reads for
// the edge sync, removal, and the per-person dwell read. They mirror the
// store contract the same way the rest of the fake does.

func (f *fakePersonRegistry) ListRegistryEmbeddings(_ context.Context, siteID string) ([]ports.RegistryEmbedding, error) {
	out := []ports.RegistryEmbedding{}
	for _, p := range f.persons {
		if p.SiteID != siteID {
			continue
		}
		if enc := f.embeddings[siteID+"|"+p.ID]; enc != "" {
			out = append(out, ports.RegistryEmbedding{
				PersonID: p.ID, BusinessID: p.BusinessID, FullName: p.FullName, EmbeddingEnc: enc,
			})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].BusinessID < out[j].BusinessID })
	return out, nil
}

func (f *fakePersonRegistry) DeleteRegistryPerson(_ context.Context, siteID, personID string) (ports.Person, error) {
	p, ok := f.persons[siteID+"|"+personID]
	if !ok {
		return ports.Person{}, ports.ErrNotFound
	}
	delete(f.persons, siteID+"|"+personID)
	delete(f.embeddings, siteID+"|"+personID)
	for id, ph := range f.photos {
		if ph.siteID == siteID && ph.personID == personID {
			delete(f.photos, id)
		}
	}
	for _, v := range f.violations {
		if v.attr.SiteID == siteID && v.attr.PersonID == p.BusinessID {
			v.attr.PersonID = ""
			v.attr.MatchSource = ""
			v.attr.MatchConfidence = nil
		}
	}
	for id, ep := range f.episodes {
		if ep.SiteID == siteID && ep.PersonID == p.BusinessID {
			delete(f.episodes, id)
		}
	}
	return p, nil
}

func (f *fakePersonRegistry) PersonDwell(_ context.Context, siteID, businessID string) (ports.PersonDwellSummary, []ports.PersonDwellEpisode, error) {
	if _, err := f.FindRegistryPersonByBusinessID(context.Background(), siteID, businessID); err != nil {
		return ports.PersonDwellSummary{}, nil, err
	}
	var summary ports.PersonDwellSummary
	episodes := []ports.PersonDwellEpisode{}
	for _, ep := range f.episodes {
		if ep.SiteID != siteID || ep.PersonID != businessID {
			continue
		}
		summary.Visits++
		summary.TotalSec += int64(ep.DurationSec)
		if ep.OverThreshold {
			summary.OverThreshold++
		}
		if int64(ep.DurationSec) > summary.LongestSec {
			summary.LongestSec = int64(ep.DurationSec)
		}
		episodes = append(episodes, ports.PersonDwellEpisode{
			ID: ep.ID, DoorID: ep.DoorID, EnteredAt: ep.EnteredAt, ExitedAt: ep.ExitedAt,
			DurationSec: ep.DurationSec, OverThreshold: ep.OverThreshold,
		})
	}
	sort.Slice(episodes, func(i, j int) bool { return episodes[i].EnteredAt.After(episodes[j].EnteredAt) })
	return summary, episodes, nil
}

func edgeRegistryRequest(siteID, siteScope string) *http.Request {
	req := httptest.NewRequest(http.MethodGet, "/api/v1/edge/person-registry?site_id="+siteID, nil)
	if siteScope != "" {
		req = req.WithContext(context.WithValue(req.Context(), "worker_site_id", siteScope))
	}
	return req
}

func decodeWireEmbedding(t *testing.T, encoded string) []float32 {
	t.Helper()
	raw, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		t.Fatalf("embedding is not base64: %v", err)
	}
	if len(raw)%4 != 0 {
		t.Fatalf("embedding byte length %d is not a float32 multiple", len(raw))
	}
	out := make([]float32, len(raw)/4)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(raw[4*i:]))
	}
	return out
}

func TestEdgePersonRegistrySync(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	ctx := context.Background()

	sealed, err := crypto.EncryptPersonEmbedding("[0.5, -0.25, 1.5]")
	if err != nil {
		t.Fatal(err)
	}
	withEmb, err := f.CreateRegistryPerson(ctx, personSiteA,
		ports.Person{BusinessID: "E-800", FullName: "Synced"}, sealed)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.CreateRegistryPerson(ctx, personSiteA,
		ports.Person{BusinessID: "E-801", FullName: "No Embedding Yet"}, ""); err != nil {
		t.Fatal(err)
	}
	// A stored value that cannot be opened is omitted, never served.
	if _, err := f.CreateRegistryPerson(ctx, personSiteA,
		ports.Person{BusinessID: "E-802", FullName: "Corrupt"}, "enc:person:v1:not-a-sealed-value"); err != nil {
		t.Fatal(err)
	}

	call := func(req *http.Request) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		s.handleEdgePersonRegistry(rec, req)
		return rec
	}

	rec := call(edgeRegistryRequest(personSiteA, ""))
	if rec.Code != http.StatusOK {
		t.Fatalf("sync: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	doc := decodeBody(t, rec)
	if doc["site_id"] != personSiteA {
		t.Fatalf("sync: wrong site %v", doc["site_id"])
	}
	version, _ := doc["version"].(string)
	if version == "" {
		t.Fatal("sync: no version")
	}
	persons, _ := doc["persons"].([]interface{})
	if len(persons) != 1 {
		t.Fatalf("sync: want exactly the one usable embedding, got %v", doc["persons"])
	}
	entry, _ := persons[0].(map[string]interface{})
	if entry["person_id"] != withEmb.ID || entry["business_id"] != "E-800" || entry["full_name"] != "Synced" {
		t.Fatalf("sync: unexpected entry %v", entry)
	}
	embeddings, _ := entry["embeddings"].([]interface{})
	if len(embeddings) != 1 {
		t.Fatalf("sync: want one embedding, got %v", entry["embeddings"])
	}
	got := decodeWireEmbedding(t, embeddings[0].(string))
	want := []float32{0.5, -0.25, 1.5}
	if len(got) != len(want) {
		t.Fatalf("sync: embedding dims %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("sync: embedding[%d] = %v, want %v", i, got[i], want[i])
		}
	}

	// The version is stable over an unchanged registry and moves when
	// an embedding changes.
	if rec := call(edgeRegistryRequest(personSiteA, "")); decodeBody(t, rec)["version"] != version {
		t.Fatal("sync: version moved over an unchanged registry")
	}
	sealed2, err := crypto.EncryptPersonEmbedding("[0.125, 0.5]")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.UpdateRegistryPerson(ctx, personSiteA, withEmb.ID, nil, &sealed2); err != nil {
		t.Fatal(err)
	}
	if rec := call(edgeRegistryRequest(personSiteA, "")); decodeBody(t, rec)["version"] == version {
		t.Fatal("sync: version did not move after an embedding change")
	}

	// A site-bound token may read only its own site's registry.
	if rec := call(edgeRegistryRequest(personSiteB, personSiteA)); rec.Code != http.StatusForbidden {
		t.Fatalf("sync cross-site: want 403, got %d", rec.Code)
	}
	if rec := call(edgeRegistryRequest(personSiteA, personSiteA)); rec.Code != http.StatusOK {
		t.Fatalf("sync own site: want 200, got %d", rec.Code)
	}
	// A missing or malformed site id is a 400, and POST is refused.
	bad := httptest.NewRequest(http.MethodGet, "/api/v1/edge/person-registry", nil)
	if rec := call(bad); rec.Code != http.StatusBadRequest {
		t.Fatalf("sync without site: want 400, got %d", rec.Code)
	}
	post := httptest.NewRequest(http.MethodPost, "/api/v1/edge/person-registry?site_id="+personSiteA, nil)
	if rec := call(post); rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("sync POST: want 405, got %d", rec.Code)
	}
}

func TestPersonDeleteIsAdminOnlyAndUnwinds(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	ctx := context.Background()
	person, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-810", FullName: "Leaving"}, "")
	if err != nil {
		t.Fatal(err)
	}
	violationID := uuid.NewString()
	f.seedViolation(personSiteA, violationID, "NO_MASK", time.Now().UTC(), "")
	if err := f.SetViolationAttribution(ctx, personSiteA, violationID, "E-810", ports.PersonMatchManual, nil); err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + person.ID

	// An operator may not destroy biometric material.
	req := httptest.NewRequest(http.MethodDelete, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusForbidden {
		t.Fatalf("operator delete: want 403, got %d", rec.Code)
	}

	req = httptest.NewRequest(http.MethodDelete, path, nil)
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusOK || decodeBody(t, rec)["deleted"] != true {
		t.Fatalf("admin delete: want 200 deleted, got %d (%s)", rec.Code, rec.Body.String())
	}
	if _, err := f.FindRegistryPerson(ctx, personSiteA, person.ID); err == nil {
		t.Fatal("delete: person still in the registry")
	}
	attr, _ := f.FindViolationAttribution(ctx, personSiteA, violationID)
	if attr.PersonID != "" {
		t.Fatalf("delete: violation still attributed to %q", attr.PersonID)
	}
	// Deleting again is a 404, not a silent success.
	req = httptest.NewRequest(http.MethodDelete, path, nil)
	req = req.WithContext(withPersonAdmin(personSiteA).Context())
	if rec := registryRequest(t, s, req, path); rec.Code != http.StatusNotFound {
		t.Fatalf("repeat delete: want 404, got %d", rec.Code)
	}
}

func TestPersonDwellEndpoint(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	ctx := context.Background()
	person, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-820", FullName: "Dweller"}, "")
	if err != nil {
		t.Fatal(err)
	}
	base := time.Date(2026, 12, 5, 9, 0, 0, 0, time.UTC)
	for i, mins := range []int{10, 45} {
		ep := ports.DwellEpisode{
			ID: uuid.NewString(), DoorID: "bathroom-1", PersonID: "E-820",
			EnteredAt: base.Add(time.Duration(i) * time.Hour),
			ExitedAt:  base.Add(time.Duration(i)*time.Hour + time.Duration(mins)*time.Minute),
		}
		ep.OverThreshold = mins > 30
		if err := f.RecordDwellEpisode(ctx, personSiteA, ep); err != nil {
			t.Fatal(err)
		}
	}
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + person.ID + "/dwell"
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := registryRequest(t, s, req, path)
	if rec.Code != http.StatusOK {
		t.Fatalf("dwell: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	body := decodeBody(t, rec)
	summary, _ := body["summary"].(map[string]interface{})
	if summary["visits"] != float64(2) || summary["total_sec"] != float64(3300) ||
		summary["over_threshold"] != float64(1) || summary["longest_sec"] != float64(2700) {
		t.Fatalf("dwell: unexpected summary %v", summary)
	}
	episodes, _ := body["episodes"].([]interface{})
	if len(episodes) != 2 {
		t.Fatalf("dwell: want 2 episodes, got %v", body["episodes"])
	}
	first, _ := episodes[0].(map[string]interface{})
	if first["door_id"] != "bathroom-1" || first["duration_sec"] != float64(2700) || first["over_threshold"] != true {
		t.Fatalf("dwell: newest episode first, unexpected %v", first)
	}

	missing := "/api/v1/sites/" + personSiteA + "/person-registry/" + uuid.NewString() + "/dwell"
	req = httptest.NewRequest(http.MethodGet, missing, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := registryRequest(t, s, req, missing); rec.Code != http.StatusNotFound {
		t.Fatalf("dwell missing person: want 404, got %d", rec.Code)
	}
}

func TestPersonJSONAndReportCarryIdentity(t *testing.T) {
	f := newFakePersonRegistry(personSiteA)
	s := personServer(t, f)
	ctx := context.Background()
	person, err := f.CreateRegistryPerson(ctx, personSiteA, ports.Person{BusinessID: "E-830", FullName: "Counted"}, "")
	if err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 12, 5, 10, 0, 0, 0, time.UTC)
	for i := 0; i < 2; i++ {
		id := uuid.NewString()
		f.seedViolation(personSiteA, id, "NO_MASK", at, "")
		if err := f.SetViolationAttribution(ctx, personSiteA, id, "E-830", ports.PersonMatchManual, nil); err != nil {
			t.Fatal(err)
		}
	}
	path := "/api/v1/sites/" + personSiteA + "/person-registry/" + person.ID
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	body := decodeBody(t, registryRequest(t, s, req, path))
	if body["site_id"] != personSiteA || body["violation_count"] != float64(2) {
		t.Fatalf("person JSON: want site_id and violation_count 2, got %v", body)
	}

	reportPath := "/api/v1/sites/" + personSiteA + "/person-reports/monthly"
	req = httptest.NewRequest(http.MethodGet, reportPath+"?month=2026-12", nil)
	req = req.WithContext(withOperator(personSiteA).Context())
	rec := httptest.NewRecorder()
	s.handleSitePersonReports(rec, req, personSiteA, personParts(reportPath))
	if rec.Code != http.StatusOK {
		t.Fatalf("report: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	rep := decodeBody(t, rec)
	rows, _ := rep["persons"].([]interface{})
	if len(rows) != 1 {
		t.Fatalf("report: want one person row, got %v", rep["persons"])
	}
	row, _ := rows[0].(map[string]interface{})
	if row["person_id"] != person.ID || row["business_id"] != "E-830" || row["total"] != float64(2) {
		t.Fatalf("report row: want person_id/business_id/total, got %v", row)
	}
	if _, present := row["photo_id"]; !present {
		t.Fatalf("report row: photo_id key missing in %v", row)
	}
}

const doorBodyWithKind = `{"id":"bath-1","name":"Bathroom","outer_line":{"a":[0,0],"b":[1,0]},"inner_line":{"a":[0,1],"b":[1,1]},"inside_point":[0.5,2],"kind":"dwell","dwell_threshold_min":20,"dwell_alert_inbox":true}`

func TestFloorDoorKinds(t *testing.T) {
	f := newFakeFloorPlan()
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.floorPlan = f

	// A dwell door round-trips its kind and dwell settings.
	rec := httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, doorBodyWithKind), zoneSite, nil)
	if rec.Code != 201 || !strings.Contains(rec.Body.String(), `"kind":"dwell"`) ||
		!strings.Contains(rec.Body.String(), `"dwell_threshold_min":20`) ||
		!strings.Contains(rec.Body.String(), `"dwell_alert_inbox":true`) {
		t.Fatalf("dwell door create: %d %s", rec.Code, rec.Body.String())
	}
	stored := f.doors["bath-1"]
	if stored.Kind != ports.DoorKindDwell || stored.DwellThresholdMin == nil || *stored.DwellThresholdMin != 20 || !stored.DwellAlertInbox {
		t.Fatalf("dwell door stored wrong: %+v", stored)
	}

	// A dwell door without a positive threshold is refused.
	for _, body := range []string{
		`{"id":"bath-2","outer_line":{"a":[0,0],"b":[1,0]},"inner_line":{"a":[0,1],"b":[1,1]},"inside_point":[0.5,2],"kind":"dwell"}`,
		`{"id":"bath-2","outer_line":{"a":[0,0],"b":[1,0]},"inner_line":{"a":[0,1],"b":[1,1]},"inside_point":[0.5,2],"kind":"dwell","dwell_threshold_min":0}`,
		`{"id":"bath-2","outer_line":{"a":[0,0],"b":[1,0]},"inner_line":{"a":[0,1],"b":[1,1]},"inside_point":[0.5,2],"kind":"sideways"}`,
	} {
		rec = httptest.NewRecorder()
		s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, body), zoneSite, nil)
		if rec.Code != 400 {
			t.Fatalf("bad dwell door %s: want 400, got %d", body, rec.Code)
		}
	}

	// A pre-kinds door body still decodes as an entrance door, and dwell
	// settings sent for a non-dwell kind are cleared, never stored.
	legacy := `{"id":"entry-1","outer_line":{"a":[0,0],"b":[1,0]},"inner_line":{"a":[0,1],"b":[1,1]},"inside_point":[0.5,2],"dwell_threshold_min":15,"dwell_alert_inbox":true}`
	rec = httptest.NewRecorder()
	s.handleFloorDoors(rec, zoneAdminReq(http.MethodPost, legacy), zoneSite, nil)
	if rec.Code != 201 || !strings.Contains(rec.Body.String(), `"kind":"entrance"`) ||
		strings.Contains(rec.Body.String(), "dwell_threshold_min") {
		t.Fatalf("legacy door create: %d %s", rec.Code, rec.Body.String())
	}
	if stored := f.doors["entry-1"]; stored.Kind != ports.DoorKindEntrance || stored.DwellThresholdMin != nil || stored.DwellAlertInbox {
		t.Fatalf("legacy door stored wrong: %+v", stored)
	}
}
