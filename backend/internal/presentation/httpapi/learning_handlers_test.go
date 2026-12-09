package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// fakeLearning mirrors the store contract in memory, including the
// idempotent-decision semantics of the real DecideReviewItem.
type fakeLearning struct {
	items    []ports.ReviewItem
	state    ports.ModelState
	hasState bool
	drift    []ports.DriftFlag
	// knownSites, when non-nil, bounds InsertReviewItem: a site outside
	// the set is unknown and earns ErrNotFound, like the real store.
	knownSites map[string]bool
	inserted   []ports.ReviewItem
}

func (f *fakeLearning) InsertReviewItem(_ context.Context, siteID string, item ports.ReviewItem) error {
	if f.knownSites != nil && !f.knownSites[siteID] {
		return ports.ErrNotFound
	}
	for _, it := range f.items {
		if it.ID == item.ID {
			return nil // a repeated id stores nothing twice
		}
	}
	item.SiteID = siteID
	if item.Status == "" {
		item.Status = ports.ReviewStatusPending
	}
	f.items = append(f.items, item)
	f.inserted = append(f.inserted, item)
	return nil
}

func (f *fakeLearning) PendingReviewItems(_ context.Context, siteID string, limit int) ([]ports.ReviewItem, int, error) {
	var out []ports.ReviewItem
	total := 0
	for _, it := range f.items {
		if it.SiteID == siteID && it.Status == ports.ReviewStatusPending {
			total++
			if len(out) < limit {
				out = append(out, it)
			}
		}
	}
	return out, total, nil
}

func (f *fakeLearning) FindReviewItem(_ context.Context, siteID, itemID string) (ports.ReviewItem, error) {
	for _, it := range f.items {
		if it.SiteID == siteID && it.ID == itemID {
			return it, nil
		}
	}
	return ports.ReviewItem{}, ports.ErrNotFound
}

func (f *fakeLearning) DecideReviewItem(_ context.Context, siteID, itemID, status, correctedClass, decidedBy string, now time.Time) (ports.ReviewItem, error) {
	for i, it := range f.items {
		if it.SiteID != siteID || it.ID != itemID {
			continue
		}
		if it.Status == ports.ReviewStatusPending {
			f.items[i].Status = status
			f.items[i].CorrectedClass = correctedClass
			f.items[i].DecidedBy = decidedBy
			f.items[i].DecidedAt = &now
			return f.items[i], nil
		}
		if it.Status == status && it.CorrectedClass == correctedClass {
			return it, nil
		}
		return ports.ReviewItem{}, ports.ErrReviewItemAlreadyDecided
	}
	return ports.ReviewItem{}, ports.ErrNotFound
}

func (f *fakeLearning) ReviewCounts(_ context.Context, siteID string) (ports.ReviewCounts, error) {
	var c ports.ReviewCounts
	for _, it := range f.items {
		if it.SiteID != siteID {
			continue
		}
		switch it.Status {
		case ports.ReviewStatusPending:
			c.Pending++
		case ports.ReviewStatusConfirmed:
			c.Confirmed++
		case ports.ReviewStatusRejected:
			c.Rejected++
		case ports.ReviewStatusCorrected:
			c.Corrected++
		}
	}
	return c, nil
}

func (f *fakeLearning) ModelState(context.Context) (ports.ModelState, bool, error) {
	return f.state, f.hasState, nil
}

func (f *fakeLearning) InsertDriftFlag(_ context.Context, flag ports.DriftFlag) error {
	if f.knownSites != nil && !f.knownSites[flag.SiteID] {
		return ports.ErrNotFound
	}
	for _, existing := range f.drift {
		if existing.ID == flag.ID && flag.ID != "" {
			return nil // a repeated id stores nothing twice
		}
	}
	f.drift = append(f.drift, flag)
	return nil
}

func (f *fakeLearning) ActiveDriftFlags(_ context.Context, siteIDs []string, includeUnscoped bool) ([]ports.DriftFlag, error) {
	out := []ports.DriftFlag{}
	for _, flag := range f.drift {
		if flag.SiteID == "" {
			if includeUnscoped {
				out = append(out, flag)
			}
			continue
		}
		for _, sid := range siteIDs {
			if flag.SiteID == sid {
				out = append(out, flag)
			}
		}
	}
	return out, nil
}

const (
	learnSiteA = "11111111-1111-4111-8111-111111111111"
	learnSiteB = "22222222-2222-4222-8222-222222222222"
	learnItem1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	learnItem2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
	learnItem3 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
)

func learningServer(f *fakeLearning) *Server {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	if f != nil {
		s.learning = f
	}
	return s
}

func withOperator(siteIDs ...string) *http.Request {
	r := httptest.NewRequest(http.MethodGet, "/", nil)
	return r.WithContext(context.WithValue(r.Context(), "user_claims",
		&UserClaims{UserID: "op-1", FullName: "Operator One", Role: "operator", SiteIDs: siteIDs}))
}

func queueRequest(siteIDs ...string) *http.Request {
	r := withOperator(siteIDs...)
	return r
}

func TestLearningReviewQueueEmptyStates(t *testing.T) {
	// No store wired at all: an empty queue, not an error.
	s := learningServer(nil)
	rec := httptest.NewRecorder()
	s.handleLearningReviewQueue(rec, queueRequest(learnSiteA))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"items":[]`) || !strings.Contains(rec.Body.String(), `"pending_count":0`) {
		t.Fatalf("no store must be an empty queue, got %d %s", rec.Code, rec.Body.String())
	}
	// Store wired, nothing queued yet.
	s = learningServer(&fakeLearning{})
	rec = httptest.NewRecorder()
	s.handleLearningReviewQueue(rec, queueRequest(learnSiteA))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"pending_count":0`) {
		t.Fatalf("empty store must be an empty queue, got %d %s", rec.Code, rec.Body.String())
	}
	// Wrong method.
	rec = httptest.NewRecorder()
	s.handleLearningReviewQueue(rec, httptest.NewRequest(http.MethodPost, "/", nil))
	if rec.Code != 405 {
		t.Fatalf("POST to the queue must be 405, got %d", rec.Code)
	}
}

func TestLearningReviewQueueAggregatesCallerSitesOldestFirst(t *testing.T) {
	conf := 0.42
	f := &fakeLearning{items: []ports.ReviewItem{
		{ID: learnItem2, SiteID: learnSiteA, CameraID: "cam2", CameraName: "Packing", PredictedClass: "carton_damaged",
			Confidence: &conf, Reason: ports.ReviewReasonSpotCheck, DetectedAt: time.Date(2026, 12, 7, 8, 0, 0, 0, time.UTC),
			Status: ports.ReviewStatusPending, CandidateClasses: []string{"carton_intact", "carton_damaged"}},
		{ID: learnItem1, SiteID: learnSiteA, CameraID: "cam1", PredictedClass: "bag",
			Reason: ports.ReviewReasonLowConfidence, DetectedAt: time.Date(2026, 12, 7, 7, 0, 0, 0, time.UTC),
			Status: ports.ReviewStatusPending, SnapshotPath: learnSiteA + "/learning/f1.jpg"},
		{ID: learnItem3, SiteID: learnSiteB, CameraID: "cam9", PredictedClass: "person_no_mask",
			Reason: ports.ReviewReasonLowConfidence, DetectedAt: time.Date(2026, 12, 7, 6, 0, 0, 0, time.UTC),
			Status: ports.ReviewStatusPending},
		{ID: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", SiteID: learnSiteA, PredictedClass: "bag",
			Reason: ports.ReviewReasonLowConfidence, DetectedAt: time.Date(2026, 12, 7, 5, 0, 0, 0, time.UTC),
			Status: ports.ReviewStatusConfirmed},
	}}
	s := learningServer(f)
	rec := httptest.NewRecorder()
	s.handleLearningReviewQueue(rec, queueRequest(learnSiteA, learnSiteB))
	body := rec.Body.String()
	var out struct {
		Items        []map[string]interface{} `json:"items"`
		PendingCount int                      `json:"pending_count"`
	}
	if err := json.Unmarshal([]byte(body), &out); err != nil {
		t.Fatalf("queue response is not the contract JSON: %v (%s)", err, body)
	}
	if rec.Code != 200 || out.PendingCount != 3 || len(out.Items) != 3 {
		t.Fatalf("queue must carry 3 pending items across both sites, got %d %s", rec.Code, body)
	}
	if out.Items[0]["id"] != learnItem3 || out.Items[1]["id"] != learnItem1 || out.Items[2]["id"] != learnItem2 {
		t.Fatalf("queue must be oldest first, got %s", body)
	}
	if out.Items[1]["has_snapshot"] != true || out.Items[0]["has_snapshot"] != false {
		t.Fatalf("has_snapshot wrong: %s", body)
	}
	if out.Items[2]["reason"] != "spot_check" || out.Items[2]["confidence"] != 0.42 {
		t.Fatalf("spot-check item fields wrong: %s", body)
	}
	// An operator of site A only never sees site B's item.
	rec = httptest.NewRecorder()
	s.handleLearningReviewQueue(rec, queueRequest(learnSiteA))
	if strings.Contains(rec.Body.String(), learnItem3) || !strings.Contains(rec.Body.String(), `"pending_count":2`) {
		t.Fatalf("site B item leaked to a site A operator: %s", rec.Body.String())
	}
}

func decideRequest(itemID, body string, siteIDs ...string) *http.Request {
	r := httptest.NewRequest(http.MethodPost, "/api/v1/learning/review-queue/"+itemID+"/decision", strings.NewReader(body))
	r = r.WithContext(context.WithValue(r.Context(), "user_claims",
		&UserClaims{UserID: "op-1", FullName: "Operator One", Role: "operator", SiteIDs: siteIDs}))
	return r
}

func TestLearningDecisionValidation(t *testing.T) {
	f := &fakeLearning{items: []ports.ReviewItem{
		{ID: learnItem1, SiteID: learnSiteA, PredictedClass: "bag", Reason: ports.ReviewReasonLowConfidence,
			Status: ports.ReviewStatusPending, CandidateClasses: []string{"bag", "raw_cake"}},
	}}
	s := learningServer(f)
	for name, body := range map[string]string{
		"not json":                           `nope`,
		"missing verdict":                    `{}`,
		"unknown verdict":                    `{"verdict":"maybe"}`,
		"unknown field":                      `{"verdict":"correct","surprise":1}`,
		"class without verdict corrected":    `{"verdict":"correct","corrected_class":"bag"}`,
		"corrected without class":            `{"verdict":"corrected"}`,
		"corrected class not a candidate":    `{"verdict":"corrected","corrected_class":"forklift"}`,
		"corrected class with control chars": "{\"verdict\":\"corrected\",\"corrected_class\":\"ba\\ng\"}",
	} {
		rec := httptest.NewRecorder()
		s.handleLearningReviewItem(rec, decideRequest(learnItem1, body, learnSiteA))
		if rec.Code != 400 {
			t.Fatalf("%s must be 400, got %d (%s)", name, rec.Code, rec.Body.String())
		}
	}
	// An item in another site is not found, never revealed.
	rec := httptest.NewRecorder()
	s.handleLearningReviewItem(rec, decideRequest(learnItem1, `{"verdict":"correct"}`, learnSiteB))
	if rec.Code != 404 {
		t.Fatalf("another site's item must be 404, got %d", rec.Code)
	}
	// A malformed id is a 400 before any lookup.
	rec = httptest.NewRecorder()
	s.handleLearningReviewItem(rec, decideRequest("not-a-uuid", `{"verdict":"correct"}`, learnSiteA))
	if rec.Code != 400 {
		t.Fatalf("malformed item id must be 400, got %d", rec.Code)
	}
	// GET on the decision path is a 405.
	r := httptest.NewRequest(http.MethodGet, "/api/v1/learning/review-queue/"+learnItem1+"/decision", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "op-1", Role: "operator", SiteIDs: []string{learnSiteA}}))
	rec = httptest.NewRecorder()
	s.handleLearningReviewItem(rec, r)
	if rec.Code != 405 {
		t.Fatalf("GET on decision must be 405, got %d", rec.Code)
	}
	// An unknown sub-action is a 404.
	r = httptest.NewRequest(http.MethodGet, "/api/v1/learning/review-queue/"+learnItem1+"/bogus", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "op-1", Role: "operator", SiteIDs: []string{learnSiteA}}))
	rec = httptest.NewRecorder()
	s.handleLearningReviewItem(rec, r)
	if rec.Code != 404 {
		t.Fatalf("unknown sub-action must be 404, got %d", rec.Code)
	}
}

func TestLearningDecisionRecordsAndIsIdempotent(t *testing.T) {
	f := &fakeLearning{items: []ports.ReviewItem{
		{ID: learnItem1, SiteID: learnSiteA, PredictedClass: "bag", Reason: ports.ReviewReasonLowConfidence,
			Status: ports.ReviewStatusPending, CandidateClasses: []string{"bag", "raw_cake"}},
		{ID: learnItem2, SiteID: learnSiteA, PredictedClass: "carton_damaged", Reason: ports.ReviewReasonSpotCheck,
			Status: ports.ReviewStatusPending, CandidateClasses: []string{"carton_intact", "carton_damaged"}},
	}}
	s := learningServer(f)

	rec := httptest.NewRecorder()
	s.handleLearningReviewItem(rec, decideRequest(learnItem1, `{"verdict":"correct"}`, learnSiteA))
	body := rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, `"status":"confirmed"`) || !strings.Contains(body, `"decided_by":"op-1"`) {
		t.Fatalf("correct verdict must record a confirmation, got %d %s", rec.Code, body)
	}
	// The same decision retried is a no-op success.
	rec = httptest.NewRecorder()
	s.handleLearningReviewItem(rec, decideRequest(learnItem1, `{"verdict":"correct"}`, learnSiteA))
	if rec.Code != 200 {
		t.Fatalf("repeating the same decision must stay 200, got %d", rec.Code)
	}
	// A different decision on the decided item is a conflict.
	rec = httptest.NewRecorder()
	s.handleLearningReviewItem(rec, decideRequest(learnItem1, `{"verdict":"wrong"}`, learnSiteA))
	if rec.Code != 409 {
		t.Fatalf("a conflicting second decision must be 409, got %d", rec.Code)
	}
	// A correction records the corrected class.
	rec = httptest.NewRecorder()
	s.handleLearningReviewItem(rec, decideRequest(learnItem2, `{"verdict":"corrected","corrected_class":"carton_intact"}`, learnSiteA))
	body = rec.Body.String()
	if rec.Code != 200 || !strings.Contains(body, `"status":"corrected"`) || !strings.Contains(body, `"corrected_class":"carton_intact"`) {
		t.Fatalf("correction must record status and class, got %d %s", rec.Code, body)
	}
	// Both items leave the pending queue.
	rec = httptest.NewRecorder()
	s.handleLearningReviewQueue(rec, queueRequest(learnSiteA))
	if !strings.Contains(rec.Body.String(), `"pending_count":0`) {
		t.Fatalf("decided items must leave the queue, got %s", rec.Body.String())
	}
}

func TestLearningModelStatusEmptyIsNullsAndZeros(t *testing.T) {
	for _, f := range []*fakeLearning{nil, {}} {
		s := learningServer(f)
		rec := httptest.NewRecorder()
		s.handleLearningModelStatus(rec, withOperator(learnSiteA))
		body := rec.Body.String()
		if rec.Code != 200 {
			t.Fatalf("model status must be 200, got %d", rec.Code)
		}
		for _, want := range []string{
			`"version":null`, `"passed":null`, `"last_retrain_at":null`,
			`"confirmed":0`, `"rejected":0`, `"drift_flags":[]`, `"classes":[]`,
		} {
			if !strings.Contains(body, want) {
				t.Fatalf("empty model status must contain %s, got %s", want, body)
			}
		}
		if strings.Contains(body, "v1") || strings.Contains(body, "candidate") && strings.Contains(body, `"status":"`) {
			t.Fatalf("empty model status must not invent versions, got %s", body)
		}
	}
}

func TestLearningModelStatusPopulated(t *testing.T) {
	deployed := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	trained := time.Date(2026, 12, 6, 22, 0, 0, 0, time.UTC)
	evaluated := time.Date(2026, 12, 6, 23, 0, 0, 0, time.UTC)
	retrained := time.Date(2026, 12, 6, 21, 0, 0, 0, time.UTC)
	driftAt := time.Date(2026, 12, 7, 6, 30, 0, 0, time.UTC)
	prec, rec_, passed, gate := 0.97, 0.93, true, false
	f := &fakeLearning{
		hasState: true,
		state: ports.ModelState{
			ProductionVersion: "v7", ProductionDeployedAt: &deployed,
			CandidateVersion: "v8", CandidateStatus: "gate_failed", CandidateTrainedAt: &trained,
			GoldGatePassed: &gate, GoldGateEvaluatedAt: &evaluated,
			GoldGateClasses: []ports.ClassGateMetric{
				{Class: "person_no_mask", Safety: true, Precision: &prec, Recall: &rec_, Passed: &passed},
			},
			LastRetrainAt: &retrained, RollbackState: "monitoring", RollbackDetail: "first 24 h after promotion",
		},
		items: []ports.ReviewItem{
			{ID: learnItem1, SiteID: learnSiteA, Status: ports.ReviewStatusConfirmed},
			{ID: learnItem2, SiteID: learnSiteA, Status: ports.ReviewStatusCorrected},
			{ID: learnItem3, SiteID: learnSiteA, Status: ports.ReviewStatusRejected},
			{ID: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", SiteID: learnSiteB, Status: ports.ReviewStatusConfirmed},
		},
		drift: []ports.DriftFlag{
			{CameraID: "cam4", CameraName: "Fryer exit", Reason: "confidence distribution shifted", DetectedAt: driftAt},
			{ID: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", SiteID: learnSiteA, CameraID: "cam9", CameraName: "Packing line", Reason: "mean confidence fell", DetectedAt: driftAt},
			{ID: "ffffffff-ffff-4fff-8fff-ffffffffffff", SiteID: learnSiteB, CameraID: "camB", CameraName: "Other site", Reason: "mean confidence fell", DetectedAt: driftAt},
		},
	}
	s := learningServer(f)
	rec := httptest.NewRecorder()
	s.handleLearningModelStatus(rec, withOperator(learnSiteA))
	body := rec.Body.String()
	if rec.Code != 200 {
		t.Fatalf("model status must be 200, got %d", rec.Code)
	}
	for _, want := range []string{
		`"version":"v7"`, `"deployed_at":"2026-12-01T09:00:00Z"`,
		`"version":"v8"`, `"status":"gate_failed"`, `"trained_at":"2026-12-06T22:00:00Z"`,
		`"passed":false`, `"evaluated_at":"2026-12-06T23:00:00Z"`,
		`"class":"person_no_mask"`, `"safety":true`, `"precision":0.97`, `"recall":0.93`,
		`"last_retrain_at":"2026-12-06T21:00:00Z"`, `"state":"monitoring"`,
		// confirmed pool = confirmed + corrected of the caller's sites only (site B excluded)
		`"confirmed":2`, `"rejected":1`,
	} {
		if !strings.Contains(body, want) {
			t.Fatalf("model status must contain %s, got %s", want, body)
		}
	}
	// Drift flags are scoped to the caller's sites (migration 00038): the
	// operator receives their own site's flag, never another site's, and
	// never a legacy flag with no recorded site; an admin receives all.
	if strings.Contains(body, `"camera_id":"cam4"`) {
		t.Fatalf("operator must not receive unscoped drift flags, got %s", body)
	}
	if strings.Contains(body, `"camera_id":"camB"`) {
		t.Fatalf("operator must not receive another site's drift flags, got %s", body)
	}
	if !strings.Contains(body, `"camera_id":"cam9"`) || !strings.Contains(body, `"site_id":"`+learnSiteA+`"`) {
		t.Fatalf("operator must receive their own site's drift flags, got %s", body)
	}
	adminReq := httptest.NewRequest(http.MethodGet, "/", nil)
	adminReq = adminReq.WithContext(context.WithValue(adminReq.Context(), "user_claims",
		&UserClaims{UserID: "admin-1", FullName: "Admin", Role: "admin"}))
	rec = httptest.NewRecorder()
	s.handleLearningModelStatus(rec, adminReq)
	if body = rec.Body.String(); !strings.Contains(body, `"camera_id":"cam4"`) ||
		!strings.Contains(body, `"detected_at":"2026-12-07T06:30:00Z"`) {
		t.Fatalf("admin must receive the drift flags, got %d %s", rec.Code, body)
	}
	rec = httptest.NewRecorder()
	s.handleLearningModelStatus(rec, httptest.NewRequest(http.MethodPost, "/", nil))
	if rec.Code != 405 {
		t.Fatalf("POST to model-status must be 405, got %d", rec.Code)
	}
}

func TestLearningSnapshotServing(t *testing.T) {
	dir := t.TempDir()
	siteDir := filepath.Join(dir, learnSiteA, "learning")
	if err := os.MkdirAll(siteDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(siteDir, "f1.jpg"), []byte("jpeg-bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "secret.jpg"), []byte("secret"), 0o644); err != nil {
		t.Fatal(err)
	}
	f := &fakeLearning{items: []ports.ReviewItem{
		{ID: learnItem1, SiteID: learnSiteA, Status: ports.ReviewStatusPending, SnapshotPath: learnSiteA + "/learning/f1.jpg"},
		{ID: learnItem2, SiteID: learnSiteA, Status: ports.ReviewStatusPending},
		{ID: learnItem3, SiteID: learnSiteA, Status: ports.ReviewStatusPending, SnapshotPath: "../secret.jpg"},
	}}
	s := learningServer(f)
	s.SetEvidenceDir(dir)
	get := func(itemID string, siteIDs ...string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodGet, "/api/v1/learning/review-queue/"+itemID+"/snapshot", nil)
		r = r.WithContext(context.WithValue(r.Context(), "user_claims",
			&UserClaims{UserID: "op-1", Role: "operator", SiteIDs: siteIDs}))
		rec := httptest.NewRecorder()
		s.handleLearningReviewItem(rec, r)
		return rec
	}
	if rec := get(learnItem1, learnSiteA); rec.Code != 200 || rec.Body.String() != "jpeg-bytes" {
		t.Fatalf("stored frame must be served, got %d %q", rec.Code, rec.Body.String())
	}
	if rec := get(learnItem2, learnSiteA); rec.Code != 404 {
		t.Fatalf("item without a frame must be 404, got %d", rec.Code)
	}
	if rec := get(learnItem3, learnSiteA); rec.Code != 404 {
		t.Fatalf("a path escaping the tenant folder must be 404, got %d", rec.Code)
	}
	if rec := get(learnItem1, learnSiteB); rec.Code != 404 {
		t.Fatalf("another site's frame must be 404, got %d", rec.Code)
	}
}
