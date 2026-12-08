package httpapi

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// The learning producer's delivery contract, as proposed in the worker
// staging (learning-producer/NOTES.md): one item per POST, worker token
// auth, the worker-supplied id as the idempotency key.

func ingestPayload() map[string]interface{} {
	return map[string]interface{}{
		"id":                learnItem1,
		"site_id":           learnSiteA,
		"camera_id":         "cam1",
		"camera_name":       "Packing line",
		"predicted_class":   "carton_damaged",
		"confidence":        0.42,
		"reason":            "low_confidence",
		"snapshot_path":     learnSiteA + "/2026/12/08/" + learnItem1 + ".jpg",
		"candidate_classes": []string{"carton_intact", "bag"},
		"detected_at":       "2026-12-08T09:30:00Z",
	}
}

func ingestBody(t *testing.T, mut func(map[string]interface{})) string {
	t.Helper()
	p := ingestPayload()
	if mut != nil {
		mut(p)
	}
	raw, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func postIngest(s *Server, body string) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	s.handleEdgeLearningReviewItem(rec, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning-review-items", strings.NewReader(body)))
	return rec
}

func TestEdgeLearningReviewItemStoresExactFields(t *testing.T) {
	f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
	s := learningServer(f)
	rec := postIngest(s, ingestBody(t, nil))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"stored":true`) {
		t.Fatalf("valid item refused: %d %s", rec.Code, rec.Body.String())
	}
	if len(f.inserted) != 1 {
		t.Fatalf("exactly one item must be stored, got %d", len(f.inserted))
	}
	it := f.inserted[0]
	if it.ID != learnItem1 || it.SiteID != learnSiteA || it.CameraID != "cam1" || it.CameraName != "Packing line" ||
		it.PredictedClass != "carton_damaged" || it.Reason != "low_confidence" ||
		it.SnapshotPath != learnSiteA+"/2026/12/08/"+learnItem1+".jpg" || it.Status != "pending" {
		t.Fatalf("stored item fields wrong: %+v", it)
	}
	if it.Confidence == nil || *it.Confidence != 0.42 {
		t.Fatalf("confidence must land exactly, got %v", it.Confidence)
	}
	if len(it.CandidateClasses) != 2 || it.CandidateClasses[0] != "carton_intact" || it.CandidateClasses[1] != "bag" {
		t.Fatalf("candidate classes wrong: %v", it.CandidateClasses)
	}
	if want := time.Date(2026, 12, 8, 9, 30, 0, 0, time.UTC); !it.DetectedAt.Equal(want) {
		t.Fatalf("detected_at must land exactly, got %v want %v", it.DetectedAt, want)
	}
	// The stored item is the tray's next pending row.
	items, total, err := f.PendingReviewItems(nil, learnSiteA, 10)
	if err != nil || total != 1 || len(items) != 1 || items[0].ID != learnItem1 {
		t.Fatalf("stored item must be pending in the queue, got %v %d %v", items, total, err)
	}
}

func TestEdgeLearningReviewItemDuplicateIDIsNoOp(t *testing.T) {
	f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
	s := learningServer(f)
	body := ingestBody(t, nil)
	for i := 0; i < 2; i++ {
		rec := postIngest(s, body)
		if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"stored":true`) {
			t.Fatalf("delivery %d must stay a 200 no-op, got %d %s", i+1, rec.Code, rec.Body.String())
		}
	}
	if len(f.inserted) != 1 || len(f.items) != 1 {
		t.Fatalf("a repeated id must store exactly one row, got %d inserts / %d items", len(f.inserted), len(f.items))
	}
}

func TestEdgeLearningReviewItemAcceptsContractEdges(t *testing.T) {
	f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
	s := learningServer(f)
	for name, mut := range map[string]func(map[string]interface{}){
		"no snapshot":       func(p map[string]interface{}) { p["snapshot_path"] = "" },
		"no candidates":     func(p map[string]interface{}) { delete(p, "candidate_classes") },
		"empty camera name": func(p map[string]interface{}) { p["camera_name"] = "" },
		"empty camera id":   func(p map[string]interface{}) { p["camera_id"] = "" },
		"confidence zero":   func(p map[string]interface{}) { p["confidence"] = 0.0 },
		"confidence one":    func(p map[string]interface{}) { p["confidence"] = 1.0 },
		"spot check":        func(p map[string]interface{}) { p["reason"] = "spot_check" },
	} {
		body := ingestBody(t, func(p map[string]interface{}) {
			p["id"] = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
			mut(p)
		})
		// Each case needs its own id space; reuse one server but a fresh fake per case.
		f = &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
		s = learningServer(f)
		if rec := postIngest(s, body); rec.Code != 200 {
			t.Fatalf("%s must be accepted, got %d %s", name, rec.Code, rec.Body.String())
		}
	}
}

func TestEdgeLearningReviewItemValidation(t *testing.T) {
	longClass := strings.Repeat("c", 101)
	manyCandidates := make([]string, 129)
	for i := range manyCandidates {
		manyCandidates[i] = "bag"
	}
	cases := map[string]func(map[string]interface{}){
		"id not a uuid":          func(p map[string]interface{}) { p["id"] = "x" },
		"id missing":             func(p map[string]interface{}) { delete(p, "id") },
		"site_id not a uuid":     func(p map[string]interface{}) { p["site_id"] = "x" },
		"camera_id too long":     func(p map[string]interface{}) { p["camera_id"] = strings.Repeat("c", 101) },
		"camera_name too long":   func(p map[string]interface{}) { p["camera_name"] = strings.Repeat("c", 201) },
		"class empty":            func(p map[string]interface{}) { p["predicted_class"] = "" },
		"class too long":         func(p map[string]interface{}) { p["predicted_class"] = longClass },
		"class control chars":    func(p map[string]interface{}) { p["predicted_class"] = "ba\ng" },
		"confidence missing":     func(p map[string]interface{}) { delete(p, "confidence") },
		"confidence null":        func(p map[string]interface{}) { p["confidence"] = nil },
		"confidence below range": func(p map[string]interface{}) { p["confidence"] = -0.1 },
		"confidence above range": func(p map[string]interface{}) { p["confidence"] = 1.1 },
		"reason unknown":         func(p map[string]interface{}) { p["reason"] = "unsure" },
		"reason missing":         func(p map[string]interface{}) { delete(p, "reason") },
		"snapshot absolute":      func(p map[string]interface{}) { p["snapshot_path"] = "/etc/passwd" },
		"snapshot escapes":       func(p map[string]interface{}) { p["snapshot_path"] = learnSiteA + "/../secret.jpg" },
		"snapshot other site":    func(p map[string]interface{}) { p["snapshot_path"] = learnSiteB + "/2026/12/08/x.jpg" },
		"snapshot backslash":     func(p map[string]interface{}) { p["snapshot_path"] = learnSiteA + "\\2026\\x.jpg" },
		"snapshot outside site":  func(p map[string]interface{}) { p["snapshot_path"] = "frames/2026/x.jpg" },
		"too many candidates":    func(p map[string]interface{}) { p["candidate_classes"] = manyCandidates },
		"candidate empty":        func(p map[string]interface{}) { p["candidate_classes"] = []string{""} },
		"candidate too long":     func(p map[string]interface{}) { p["candidate_classes"] = []string{longClass} },
		"candidate control char": func(p map[string]interface{}) { p["candidate_classes"] = []string{"ba\tg"} },
		"detected_at missing":    func(p map[string]interface{}) { delete(p, "detected_at") },
		"unknown field":          func(p map[string]interface{}) { p["surprise"] = 1 },
	}
	for name, mut := range cases {
		f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
		s := learningServer(f)
		rec := postIngest(s, ingestBody(t, mut))
		if rec.Code != 400 {
			t.Fatalf("%s must be 400, got %d (%s)", name, rec.Code, rec.Body.String())
		}
		if len(f.inserted) != 0 {
			t.Fatalf("%s must store nothing, got %d items", name, len(f.inserted))
		}
	}
	// Raw bodies the strict decoder itself refuses.
	f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
	s := learningServer(f)
	for name, body := range map[string]string{
		"not json":          `nope`,
		"confidence string": strings.Replace(ingestBody(t, nil), `"confidence":0.42`, `"confidence":"high"`, 1),
		"detected_at junk":  strings.Replace(ingestBody(t, nil), `"detected_at":"2026-12-08T09:30:00Z"`, `"detected_at":"yesterday"`, 1),
		"body over the cap": `{"id":"` + strings.Repeat("a", 70_000) + `"}`,
	} {
		if rec := postIngest(s, body); rec.Code != 400 {
			t.Fatalf("%s must be 400, got %d", name, rec.Code)
		}
	}
}

func TestEdgeLearningReviewItemUnknownSiteAndNoStore(t *testing.T) {
	// A well-formed report for a site the store does not know is a 404,
	// never a stored row and never a 500.
	f := &fakeLearning{knownSites: map[string]bool{learnSiteB: true}}
	s := learningServer(f)
	rec := postIngest(s, ingestBody(t, nil))
	if rec.Code != 404 {
		t.Fatalf("unknown site must be 404, got %d %s", rec.Code, rec.Body.String())
	}
	if len(f.inserted) != 0 {
		t.Fatalf("unknown site must store nothing, got %d items", len(f.inserted))
	}
	// No store wired at all is a 503, like the production ingestion.
	s2 := learningServer(nil)
	rec = postIngest(s2, ingestBody(t, nil))
	if rec.Code != 503 {
		t.Fatalf("no store must be 503, got %d", rec.Code)
	}
	// GET on the ingestion path is a 405.
	rec = httptest.NewRecorder()
	s.handleEdgeLearningReviewItem(rec, httptest.NewRequest(http.MethodGet, "/api/v1/edge/learning-review-items", nil))
	if rec.Code != 405 {
		t.Fatalf("GET must be 405, got %d", rec.Code)
	}
}

func TestEdgeLearningReviewItemWorkerAuth(t *testing.T) {
	f := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
	s := learningServer(f)
	s.SetWorkerSharedToken("worker-secret")
	mux := http.NewServeMux()
	s.RegisterRoutes(mux)
	call := func(token string) int {
		r := httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning-review-items", strings.NewReader(ingestBody(t, nil)))
		r.RemoteAddr = "203.0.113.9:4321"
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, r)
		return rec.Code
	}
	if code := call(""); code != 401 {
		t.Fatalf("no worker token must be 401, got %d", code)
	}
	if code := call("wrong-secret"); code != 401 {
		t.Fatalf("wrong worker token must be 401, got %d", code)
	}
	if code := call("worker-secret"); code != 200 {
		t.Fatalf("the worker token must be accepted, got %d", code)
	}
	if len(f.inserted) != 1 {
		t.Fatalf("only the authorized call may store, got %d items", len(f.inserted))
	}
}
