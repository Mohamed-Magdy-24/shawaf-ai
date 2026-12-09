package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// fakeLoop mirrors the governed loop's store contract in memory: one
// open job at a time, the gate record checked at promotion, the deploy
// pointer swapped atomically with the rollback target. It shares the
// model-state record with the fakeLearning it is wired beside, the way
// the real store shares learning_model_state between both interfaces.
type fakeLoop struct {
	learning *fakeLearning

	jobs     []ports.RetrainJob
	versions map[string]*ports.ModelVersion
	evals    []ports.GateEvaluation
	decided  map[string]int
	feedback map[string][2]int // site -> {wrong, total} for the handler's window
	jobSeq   int
}

func newFakeLoop(learning *fakeLearning) *fakeLoop {
	return &fakeLoop{
		learning: learning,
		versions: map[string]*ports.ModelVersion{},
		decided:  map[string]int{},
		feedback: map[string][2]int{},
	}
}

func (f *fakeLoop) openJob() *ports.RetrainJob {
	for i := range f.jobs {
		if f.jobs[i].Status == ports.RetrainJobQueued || f.jobs[i].Status == ports.RetrainJobClaimed {
			return &f.jobs[i]
		}
	}
	return nil
}

func (f *fakeLoop) MaybeEnqueueRetrain(_ context.Context, threshold int, now time.Time) (ports.RetrainJob, bool, error) {
	if open := f.openJob(); open != nil {
		return *open, false, nil
	}
	bestClass, bestCount := "", 0
	for class, n := range f.decided {
		if n > bestCount || (n == bestCount && class < bestClass) {
			bestClass, bestCount = class, n
		}
	}
	if bestCount < threshold {
		return ports.RetrainJob{}, false, nil
	}
	f.jobSeq++
	job := ports.RetrainJob{
		// UUID-shaped ids keep the edge claim/finish handlers' parsing honest.
		ID:           fmt.Sprintf("99999999-9999-4999-8999-%012d", f.jobSeq),
		TriggerClass: bestClass,
		DecidedCount: bestCount, Threshold: threshold,
		Status: ports.RetrainJobQueued, CreatedAt: now,
	}
	f.jobs = append(f.jobs, job)
	return job, true, nil
}

func (f *fakeLoop) ListRetrainJobs(_ context.Context, limit int) ([]ports.RetrainJob, error) {
	out := []ports.RetrainJob{}
	for i := len(f.jobs) - 1; i >= 0 && len(out) < limit; i-- {
		out = append(out, f.jobs[i])
	}
	return out, nil
}

func (f *fakeLoop) ClaimRetrainJob(_ context.Context, jobID string, now time.Time) (ports.RetrainJob, error) {
	for i := range f.jobs {
		if f.jobs[i].ID == jobID && f.jobs[i].Status == ports.RetrainJobQueued {
			f.jobs[i].Status = ports.RetrainJobClaimed
			f.jobs[i].ClaimedAt = &now
			return f.jobs[i], nil
		}
	}
	return ports.RetrainJob{}, ports.ErrRetrainJobNotOpen
}

func (f *fakeLoop) FinishRetrainJob(_ context.Context, jobID string, ok bool, candidateVersion, detail string, now time.Time) (ports.RetrainJob, error) {
	for i := range f.jobs {
		if f.jobs[i].ID != jobID || f.jobs[i].Status != ports.RetrainJobClaimed {
			continue
		}
		f.jobs[i].Status = ports.RetrainJobFailed
		if ok {
			f.jobs[i].Status = ports.RetrainJobDone
		}
		f.jobs[i].CandidateVersion = candidateVersion
		f.jobs[i].Detail = detail
		f.jobs[i].FinishedAt = &now
		if ok && candidateVersion != "" {
			if _, exists := f.versions[candidateVersion]; !exists {
				f.versions[candidateVersion] = &ports.ModelVersion{Version: candidateVersion, Status: ports.ModelVersionCandidate}
			}
			f.learning.state.CandidateVersion = candidateVersion
			f.learning.state.CandidateStatus = ports.CandidateStatusTraining
			f.learning.state.CandidateTrainedAt = &now
			f.learning.state.LastRetrainAt = &now
			f.learning.hasState = true
		}
		return f.jobs[i], nil
	}
	return ports.RetrainJob{}, ports.ErrRetrainJobNotOpen
}

func (f *fakeLoop) ProductionMetrics(_ context.Context) (string, []ports.ClassGateMetric, bool, error) {
	for _, v := range f.versions {
		if v.Status == ports.ModelVersionProduction {
			return v.Version, v.Metrics, true, nil
		}
	}
	if f.learning != nil && f.learning.hasState && f.learning.state.ProductionVersion != "" {
		return f.learning.state.ProductionVersion, nil, true, nil
	}
	return "", nil, false, nil
}

func (f *fakeLoop) RecordGateEvaluation(_ context.Context, eval ports.GateEvaluation, now time.Time) error {
	v, ok := f.versions[eval.CandidateVersion]
	if !ok {
		return ports.ErrCandidateNotFound
	}
	v.Metrics = eval.Classes
	eval.CreatedAt = now
	f.evals = append(f.evals, eval)
	f.learning.state.CandidateVersion = eval.CandidateVersion
	if eval.Passed {
		f.learning.state.CandidateStatus = ports.CandidateStatusGatePassed
	} else {
		f.learning.state.CandidateStatus = ports.CandidateStatusGateFailed
	}
	passed := eval.Passed
	f.learning.state.GoldGatePassed = &passed
	f.learning.state.GoldGateEvaluatedAt = &now
	f.learning.state.GoldGateClasses = eval.Classes
	f.learning.hasState = true
	return nil
}

func (f *fakeLoop) RegisterBaseline(_ context.Context, version string, metrics []ports.ClassGateMetric, artifactRef string, now time.Time) error {
	if !f.learning.hasState || f.learning.state.ProductionVersion != version {
		return ports.ErrCandidateNotFound
	}
	v, ok := f.versions[version]
	if !ok {
		v = &ports.ModelVersion{Version: version, Status: ports.ModelVersionProduction}
		f.versions[version] = v
	}
	v.Metrics = metrics
	if artifactRef != "" {
		v.ArtifactRef = artifactRef
	}
	return nil
}

func (f *fakeLoop) PromoteCandidate(_ context.Context, candidateVersion string, baselineRate *float64, baselineSample int, now time.Time) (ports.ModelState, error) {
	v, ok := f.versions[candidateVersion]
	if !ok {
		return ports.ModelState{}, ports.ErrCandidateNotFound
	}
	current := f.learning.state.ProductionVersion
	passed := false
	for _, e := range f.evals {
		if e.CandidateVersion == candidateVersion && e.Passed && e.ProductionVersion == current {
			passed = true
		}
	}
	if !passed {
		return ports.ModelState{}, ports.ErrGateNotPassed
	}
	if cur, ok := f.versions[current]; ok {
		cur.Status = ports.ModelVersionRetired
	}
	v.Status = ports.ModelVersionProduction
	v.DeployedAt = &now
	st := &f.learning.state
	st.PreviousVersion = current
	st.ProductionVersion = candidateVersion
	st.ProductionDeployedAt = &now
	st.CandidateVersion = ""
	st.CandidateStatus = ports.CandidateStatusPromoted
	st.RollbackState = ports.RollbackStateMonitoring
	st.RollbackDetail = ""
	st.RollbackBaselineRate = baselineRate
	st.RollbackBaselineSample = baselineSample
	f.learning.hasState = true
	return *st, nil
}

func (f *fakeLoop) Rollback(_ context.Context, detail string, now time.Time) (ports.ModelState, error) {
	st := &f.learning.state
	if !f.learning.hasState || st.PreviousVersion == "" {
		return ports.ModelState{}, ports.ErrNoPreviousModel
	}
	if cur, ok := f.versions[st.ProductionVersion]; ok {
		cur.Status = ports.ModelVersionRolledBack
	}
	prev := st.PreviousVersion
	if v, ok := f.versions[prev]; ok {
		v.Status = ports.ModelVersionProduction
		v.DeployedAt = &now
	}
	st.ProductionVersion = prev
	st.ProductionDeployedAt = &now
	st.PreviousVersion = ""
	st.RollbackState = ports.RollbackStateRolledBack
	st.RollbackDetail = detail
	st.RollbackBaselineRate = nil
	st.RollbackBaselineSample = 0
	return *st, nil
}

func (f *fakeLoop) CloseRollbackWatch(_ context.Context, detail string, _ time.Time) error {
	if f.learning.state.RollbackState == ports.RollbackStateMonitoring {
		f.learning.state.RollbackState = ports.RollbackStateNone
		f.learning.state.RollbackDetail = detail
	}
	return nil
}

func (f *fakeLoop) FeedbackStats(_ context.Context, siteID string, _, _ time.Time) (int, int, error) {
	stats := f.feedback[siteID]
	return stats[0], stats[1], nil
}

// fakeSiteStore is the smallest ports.SiteStore that reports a fixed
// set of active sites; the rollback watch aggregates verdicts over them.
type fakeSiteStore struct{ ids []string }

func (f *fakeSiteStore) ListSites(context.Context) ([]ports.SiteRecord, error) {
	return nil, nil
}
func (f *fakeSiteStore) CreateSite(context.Context, ports.SiteRecord) error { return nil }
func (f *fakeSiteStore) ListActiveSiteIDs(context.Context) []string         { return f.ids }
func (f *fakeSiteStore) SiteTimezone(context.Context, string) string        { return "" }
func (f *fakeSiteStore) ListZones(context.Context, string) ([]ports.ZoneRow, error) {
	return nil, nil
}
func (f *fakeSiteStore) SiteMetricCounts(context.Context, string) (map[string]int, error) {
	return nil, nil
}
func (f *fakeSiteStore) ExportEventRows(context.Context, string) ([][]string, error) {
	return nil, nil
}
func (f *fakeSiteStore) ExportEmployeeRows(context.Context, string) ([][]string, error) {
	return nil, nil
}
func (f *fakeSiteStore) SiteName(context.Context, string) string { return "" }

func loopServer(learning *fakeLearning, loop *fakeLoop) *Server {
	s := learningServer(learning)
	if loop != nil {
		s.learningLoop = loop
	}
	return s
}

func withAdmin() *http.Request {
	r := httptest.NewRequest(http.MethodPost, "/", nil)
	return r.WithContext(context.WithValue(r.Context(), "user_claims",
		&UserClaims{UserID: "admin-1", FullName: "Admin", Role: "admin"}))
}

func withOperatorPost(siteIDs ...string) *http.Request {
	r := httptest.NewRequest(http.MethodPost, "/", nil)
	return r.WithContext(context.WithValue(r.Context(), "user_claims",
		&UserClaims{UserID: "op-1", FullName: "Operator One", Role: "operator", SiteIDs: siteIDs}))
}

func postJSON(t *testing.T, handler http.HandlerFunc, req *http.Request, body string) *httptest.ResponseRecorder {
	t.Helper()
	req.Body = io.NopCloser(strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	handler(rec, req)
	return rec
}

func TestEdgeDriftFlagIngestion(t *testing.T) {
	learning := &fakeLearning{knownSites: map[string]bool{learnSiteA: true}}
	s := loopServer(learning, newFakeLoop(learning))
	detected := time.Date(2026, 12, 7, 6, 30, 0, 0, time.UTC).Format(time.RFC3339)
	body := `{"id":"12121212-1212-4121-8121-121212121212","site_id":"` + learnSiteA +
		`","camera_id":"cam4","camera_name":"Fryer exit","reason":"mean confidence fell 0.21","detected_at":"` + detected + `"}`

	rec := postJSON(t, s.handleEdgeDriftFlag, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/drift-flags", nil), body)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"stored":true`) {
		t.Fatalf("a valid drift flag must be stored, got %d %s", rec.Code, rec.Body.String())
	}
	if len(learning.drift) != 1 || learning.drift[0].SiteID != learnSiteA || learning.drift[0].CameraID != "cam4" {
		t.Fatalf("the flag must be stored with its site, got %+v", learning.drift)
	}
	// A retry with the same id is a no-op.
	rec = postJSON(t, s.handleEdgeDriftFlag, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/drift-flags", nil), body)
	if rec.Code != 200 || len(learning.drift) != 1 {
		t.Fatalf("a retried flag must store nothing twice, got %d flags=%d", rec.Code, len(learning.drift))
	}
	// An unknown site is a 404, never a stored flag.
	unknown := strings.Replace(body, learnSiteA, learnSiteB, 1)
	unknown = strings.Replace(unknown, "12121212-1212-4121-8121-121212121212", "34343434-3434-4343-8434-343434343434", 1)
	rec = postJSON(t, s.handleEdgeDriftFlag, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/drift-flags", nil), unknown)
	if rec.Code != 404 {
		t.Fatalf("an unknown site must be 404, got %d", rec.Code)
	}
	// Validation: missing reason, bad ids, zero timestamp all earn a 400.
	for name, bad := range map[string]string{
		"no reason":   strings.Replace(body, `"reason":"mean confidence fell 0.21"`, `"reason":""`, 1),
		"bad flag id": strings.Replace(body, "12121212-1212-4121-8121-121212121212", "x", 1),
		"bad site id": strings.Replace(body, learnSiteA, "not-a-uuid", 1),
		"zero time":   strings.Replace(body, detected, "0001-01-01T00:00:00Z", 1),
	} {
		rec = postJSON(t, s.handleEdgeDriftFlag, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/drift-flags", nil), bad)
		if rec.Code != 400 {
			t.Fatalf("%s: must be 400, got %d", name, rec.Code)
		}
	}
	// A per-site worker token bound to another site is refused.
	scoped := httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/drift-flags", nil)
	scoped = scoped.WithContext(context.WithValue(scoped.Context(), "worker_site_id", learnSiteB))
	rec = postJSON(t, s.handleEdgeDriftFlag, scoped, body)
	if rec.Code != 403 {
		t.Fatalf("a site-bound token reporting for another site must be 403, got %d", rec.Code)
	}
	// GET is not the route's method; no store is a 503.
	rec = httptest.NewRecorder()
	s.handleEdgeDriftFlag(rec, httptest.NewRequest(http.MethodGet, "/api/v1/edge/learning/drift-flags", nil))
	if rec.Code != 405 {
		t.Fatalf("GET must be 405, got %d", rec.Code)
	}
	bare := loopServer(nil, nil)
	rec = postJSON(t, bare.handleEdgeDriftFlag, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/drift-flags", nil), body)
	if rec.Code != 503 {
		t.Fatalf("no learning store must be 503, got %d", rec.Code)
	}
}

func TestRetrainTriggerFiresOnceAtThreshold(t *testing.T) {
	t.Setenv("EDGED_LEARNING_RETRAIN_THRESHOLD", "3")
	learning := &fakeLearning{
		knownSites: map[string]bool{learnSiteA: true},
		items: []ports.ReviewItem{
			{ID: learnItem1, SiteID: learnSiteA, PredictedClass: "person_no_mask", Status: ports.ReviewStatusPending},
		},
	}
	loop := newFakeLoop(learning)
	loop.decided["person_no_mask"] = 2 // one decision below the threshold
	s := loopServer(learning, loop)

	decide := func() *httptest.ResponseRecorder {
		req := withOperatorPost(learnSiteA)
		req.Body = io.NopCloser(strings.NewReader(`{"verdict":"correct"}`))
		rec := httptest.NewRecorder()
		s.handleLearningDecision(rec, req, learnItem1)
		return rec
	}
	if rec := decide(); rec.Code != 200 {
		t.Fatalf("the decision itself must succeed, got %d %s", rec.Code, rec.Body.String())
	}
	if len(loop.jobs) != 0 {
		t.Fatalf("below the threshold no job may be enqueued, got %+v", loop.jobs)
	}
	// The pool reaches the threshold: the next decision enqueues exactly
	// one job, and further trigger evaluations add none while it is open.
	loop.decided["person_no_mask"] = 3
	s.maybeTriggerRetrain(httptest.NewRequest(http.MethodPost, "/", nil))
	s.maybeTriggerRetrain(httptest.NewRequest(http.MethodPost, "/", nil))
	if len(loop.jobs) != 1 || loop.jobs[0].Status != ports.RetrainJobQueued {
		t.Fatalf("exactly one queued job must exist, got %+v", loop.jobs)
	}
	if loop.jobs[0].TriggerClass != "person_no_mask" || loop.jobs[0].DecidedCount != 3 || loop.jobs[0].Threshold != 3 {
		t.Fatalf("the job must record its trigger, got %+v", loop.jobs[0])
	}
	// The scheduled edge check reports the same open job, enqueuing none.
	rec := postJSON(t, s.handleEdgeRetrainCheck, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/retrain-check", nil), "")
	var out map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil || out["enqueued"] != false || out["job"] == nil {
		t.Fatalf("the edge check must report the open job without enqueueing, got %s", rec.Body.String())
	}
	// The operator list shows the job.
	rec = httptest.NewRecorder()
	s.handleLearningRetrainJobs(rec, withOperator(learnSiteA))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"trigger_class":"person_no_mask"`) {
		t.Fatalf("the job list must show the job, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestRetrainJobLifecycle(t *testing.T) {
	learning := &fakeLearning{}
	loop := newFakeLoop(learning)
	loop.decided["bag"] = 60
	s := loopServer(learning, loop)
	job, enqueued, err := loop.MaybeEnqueueRetrain(context.Background(), 50, time.Now().UTC())
	if err != nil || !enqueued {
		t.Fatalf("setup: a job must be enqueued, err=%v", err)
	}
	claim := "/api/v1/edge/learning/retrain-jobs/" + job.ID + "/claim"
	finish := "/api/v1/edge/learning/retrain-jobs/" + job.ID + "/finish"

	// Finishing an unclaimed job is a conflict.
	rec := postJSON(t, s.handleEdgeRetrainJob, httptest.NewRequest(http.MethodPost, finish, nil), `{"ok":true,"candidate_version":"v9"}`)
	if rec.Code != 409 {
		t.Fatalf("finishing an unclaimed job must be 409, got %d", rec.Code)
	}
	rec = postJSON(t, s.handleEdgeRetrainJob, httptest.NewRequest(http.MethodPost, claim, nil), "")
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"status":"claimed"`) {
		t.Fatalf("the claim must succeed, got %d %s", rec.Code, rec.Body.String())
	}
	rec = postJSON(t, s.handleEdgeRetrainJob, httptest.NewRequest(http.MethodPost, claim, nil), "")
	if rec.Code != 409 {
		t.Fatalf("a second claim must be 409, got %d", rec.Code)
	}
	rec = postJSON(t, s.handleEdgeRetrainJob, httptest.NewRequest(http.MethodPost, finish, nil), `{"ok":true,"candidate_version":"v9"}`)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"status":"done"`) {
		t.Fatalf("the finish must succeed, got %d %s", rec.Code, rec.Body.String())
	}
	if v, ok := loop.versions["v9"]; !ok || v.Status != ports.ModelVersionCandidate {
		t.Fatalf("finishing must register the candidate, got %+v", loop.versions)
	}
	if learning.state.CandidateVersion != "v9" || learning.state.CandidateStatus != ports.CandidateStatusTraining {
		t.Fatalf("the model state must point at the candidate, got %+v", learning.state)
	}
	// A successful finish without a candidate version is refused at the door.
	job2, _, _ := loop.MaybeEnqueueRetrain(context.Background(), 50, time.Now().UTC())
	if job2.ID == "" {
		t.Fatal("setup: a second job must enqueue once the first is done")
	}
	postJSON(t, s.handleEdgeRetrainJob, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/retrain-jobs/"+job2.ID+"/claim", nil), "")
	rec = postJSON(t, s.handleEdgeRetrainJob, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/retrain-jobs/"+job2.ID+"/finish", nil), `{"ok":true}`)
	if rec.Code != 400 {
		t.Fatalf("a successful finish without a candidate version must be 400, got %d", rec.Code)
	}
}

func gateBody(candidate string, maskP, maskR float64) string {
	metrics, _ := json.Marshal(map[string]interface{}{
		"candidate_version": candidate,
		"classes": []map[string]interface{}{
			{"class": "person_no_hairnet", "safety": true, "precision": maskP, "recall": maskR},
			{"class": "person_no_mask", "safety": true, "precision": maskP, "recall": maskR},
			{"class": "person_smoking", "safety": true, "precision": maskP, "recall": maskR},
			{"class": "carton_intact", "safety": false, "precision": 0.9, "recall": 0.9},
		},
	})
	return string(metrics)
}

func TestGateEvaluationAndPromotion(t *testing.T) {
	deployed := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	learning := &fakeLearning{
		hasState: true,
		state:    ports.ModelState{ProductionVersion: "v7", ProductionDeployedAt: &deployed},
	}
	loop := newFakeLoop(learning)
	loop.versions["v9"] = &ports.ModelVersion{Version: "v9", Status: ports.ModelVersionCandidate}
	s := loopServer(learning, loop)
	gate := "/api/v1/edge/learning/gate-evaluations"

	// Promotion before any evaluation: the gate record is missing, so the
	// store refuses — there is no silent deploy.
	rec := postJSON(t, s.handleLearningPromote, withAdmin(), `{"candidate_version":"v9"}`)
	if rec.Code != 409 {
		t.Fatalf("promotion without a gate evaluation must be 409, got %d %s", rec.Code, rec.Body.String())
	}
	// A non-admin operator cannot promote even a gate-passed candidate.
	rec = postJSON(t, s.handleLearningPromote, withOperatorPost(learnSiteA), `{"candidate_version":"v9"}`)
	if rec.Code != 403 {
		t.Fatalf("a non-admin promotion must be 403, got %d", rec.Code)
	}
	// Baseline registration for the deployed model, then a losing
	// candidate: the server computes the refusal itself.
	rec = postJSON(t, s.handleEdgeGateEvaluation, httptest.NewRequest(http.MethodPost, gate, nil), gateBody("v7", 0.90, 0.80))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"registered":true`) {
		t.Fatalf("the production submission must register the baseline, got %d %s", rec.Code, rec.Body.String())
	}
	rec = postJSON(t, s.handleEdgeGateEvaluation, httptest.NewRequest(http.MethodPost, gate, nil), gateBody("v9", 0.88, 0.85))
	var verdict map[string]interface{}
	if err := json.Unmarshal(rec.Body.Bytes(), &verdict); err != nil || verdict["passed"] != false {
		t.Fatalf("a candidate regressing on precision must fail, got %s", rec.Body.String())
	}
	rec = postJSON(t, s.handleLearningPromote, withAdmin(), `{"candidate_version":"v9"}`)
	if rec.Code != 409 {
		t.Fatalf("promotion of a gate-failed candidate must be 409, got %d", rec.Code)
	}
	// A winning candidate passes and promotes; the watch opens.
	loop.versions["v10"] = &ports.ModelVersion{Version: "v10", Status: ports.ModelVersionCandidate}
	rec = postJSON(t, s.handleEdgeGateEvaluation, httptest.NewRequest(http.MethodPost, gate, nil), gateBody("v10", 0.93, 0.84))
	if err := json.Unmarshal(rec.Body.Bytes(), &verdict); err != nil || verdict["passed"] != true {
		t.Fatalf("a candidate beating production on both metrics must pass, got %s", rec.Body.String())
	}
	rec = postJSON(t, s.handleLearningPromote, withAdmin(), `{"candidate_version":"v10"}`)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"production_version":"v10"`) ||
		!strings.Contains(rec.Body.String(), `"previous_version":"v7"`) ||
		!strings.Contains(rec.Body.String(), `"state":"monitoring"`) {
		t.Fatalf("the promotion must swap production and open the watch, got %d %s", rec.Code, rec.Body.String())
	}
	if loop.versions["v7"].Status != ports.ModelVersionRetired || loop.versions["v10"].Status != ports.ModelVersionProduction {
		t.Fatalf("registry statuses must follow the swap, got %+v", loop.versions)
	}
	// An unregistered candidate's evaluation is a 404, not a stored verdict.
	rec = postJSON(t, s.handleEdgeGateEvaluation, httptest.NewRequest(http.MethodPost, gate, nil), gateBody("ghost", 0.99, 0.99))
	if rec.Code != 404 {
		t.Fatalf("an unregistered candidate must be 404, got %d", rec.Code)
	}
	// A caller-supplied verdict is stripped: the same losing metrics with
	// "passed":true smuggled into a class still fail — the server computes
	// every verdict itself.
	smuggled := `{"candidate_version":"v9","classes":[` +
		`{"class":"person_no_hairnet","safety":true,"precision":0.88,"recall":0.85,"passed":true},` +
		`{"class":"person_no_mask","safety":true,"precision":0.88,"recall":0.85,"passed":true},` +
		`{"class":"person_smoking","safety":true,"precision":0.88,"recall":0.85,"passed":true},` +
		`{"class":"carton_intact","safety":false,"precision":0.9,"recall":0.9,"passed":true}]}`
	rec = postJSON(t, s.handleEdgeGateEvaluation, httptest.NewRequest(http.MethodPost, gate, nil), smuggled)
	if err := json.Unmarshal(rec.Body.Bytes(), &verdict); err != nil || verdict["passed"] != false {
		t.Fatalf("a smuggled verdict must never pass, got %s", rec.Body.String())
	}
}

func TestRollbackWatch(t *testing.T) {
	now := time.Now().UTC()
	deployed := now.Add(-2 * time.Hour)
	baseline := 0.10
	learning := &fakeLearning{
		hasState: true,
		state: ports.ModelState{
			ProductionVersion: "v10", ProductionDeployedAt: &deployed,
			PreviousVersion: "v7", RollbackState: ports.RollbackStateMonitoring,
			RollbackBaselineRate: &baseline, RollbackBaselineSample: 40,
		},
	}
	loop := newFakeLoop(learning)
	loop.versions["v10"] = &ports.ModelVersion{Version: "v10", Status: ports.ModelVersionProduction}
	loop.versions["v7"] = &ports.ModelVersion{Version: "v7", Status: ports.ModelVersionRetired}
	s := loopServer(learning, loop)
	check := "/api/v1/edge/learning/rollback-check"

	// Too few verdicts: nothing is judged, nothing rolls back.
	rec := postJSON(t, s.handleEdgeRollbackCheck, httptest.NewRequest(http.MethodPost, check, nil), "")
	if !strings.Contains(rec.Body.String(), `"rolled_back":false`) || !strings.Contains(rec.Body.String(), "too few") {
		t.Fatalf("an undersampled window must not roll back, got %s", rec.Body.String())
	}
	// A healthy rate (within baseline + margin): no rollback. The handler
	// aggregates verdicts over the active sites, so the regression path
	// runs on a server whose site store reports the site.
	s2 := loopServer(learning, loop)
	s2.siteStore = &fakeSiteStore{ids: []string{learnSiteA}}
	loop.feedback[learnSiteA] = [2]int{3, 30} // 10% wrong: at baseline
	rec = postJSON(t, s2.handleEdgeRollbackCheck, httptest.NewRequest(http.MethodPost, check, nil), "")
	if !strings.Contains(rec.Body.String(), `"rolled_back":false`) {
		t.Fatalf("a rate at baseline must not roll back, got %s", rec.Body.String())
	}
	// A regressed rate (30% wrong vs 10% baseline + 5% margin): rollback.
	loop.feedback[learnSiteA] = [2]int{9, 30}
	rec = postJSON(t, s2.handleEdgeRollbackCheck, httptest.NewRequest(http.MethodPost, check, nil), "")
	if !strings.Contains(rec.Body.String(), `"rolled_back":true`) ||
		!strings.Contains(rec.Body.String(), `"production_version":"v7"`) {
		t.Fatalf("a regressed rate must roll back to the previous model, got %s", rec.Body.String())
	}
	if learning.state.RollbackState != ports.RollbackStateRolledBack || learning.state.ProductionVersion != "v7" {
		t.Fatalf("the state must record the rollback, got %+v", learning.state)
	}
	// After the rollback the watch is closed: further checks are no-ops,
	// and a manual rollback finds no previous model.
	rec = postJSON(t, s2.handleEdgeRollbackCheck, httptest.NewRequest(http.MethodPost, check, nil), "")
	if !strings.Contains(rec.Body.String(), "no rollback watch is open") {
		t.Fatalf("a closed watch must stay closed, got %s", rec.Body.String())
	}
	rec = postJSON(t, s2.handleLearningRollback, withAdmin(), `{"reason":"still bad"}`)
	if rec.Code != 409 {
		t.Fatalf("a rollback with no previous model must be 409, got %d", rec.Code)
	}
}

func TestRollbackWatchExpiryClosesWatch(t *testing.T) {
	deployed := time.Now().UTC().Add(-25 * time.Hour)
	learning := &fakeLearning{
		hasState: true,
		state: ports.ModelState{
			ProductionVersion: "v10", ProductionDeployedAt: &deployed,
			PreviousVersion: "v7", RollbackState: ports.RollbackStateMonitoring,
		},
	}
	s := loopServer(learning, newFakeLoop(learning))
	rec := postJSON(t, s.handleEdgeRollbackCheck, httptest.NewRequest(http.MethodPost, "/api/v1/edge/learning/rollback-check", nil), "")
	if !strings.Contains(rec.Body.String(), "window expired") {
		t.Fatalf("an expired window must close the watch, got %s", rec.Body.String())
	}
	if learning.state.RollbackState != ports.RollbackStateNone {
		t.Fatalf("the watch must be closed, got %+v", learning.state)
	}
}

func TestManualRollback(t *testing.T) {
	deployed := time.Date(2026, 12, 5, 9, 0, 0, 0, time.UTC)
	learning := &fakeLearning{
		hasState: true,
		state: ports.ModelState{
			ProductionVersion: "v10", ProductionDeployedAt: &deployed,
			PreviousVersion: "v7", RollbackState: ports.RollbackStateMonitoring,
		},
	}
	loop := newFakeLoop(learning)
	loop.versions["v10"] = &ports.ModelVersion{Version: "v10", Status: ports.ModelVersionProduction}
	loop.versions["v7"] = &ports.ModelVersion{Version: "v7", Status: ports.ModelVersionRetired}
	s := loopServer(learning, loop)
	rec := postJSON(t, s.handleLearningRollback, withOperatorPost(learnSiteA), `{"reason":"bad"}`)
	if rec.Code != 403 {
		t.Fatalf("a non-admin rollback must be 403, got %d", rec.Code)
	}
	rec = postJSON(t, s.handleLearningRollback, withAdmin(), `{"reason":"operators report nonsense alerts"}`)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"production_version":"v7"`) {
		t.Fatalf("the manual rollback must restore the previous model, got %d %s", rec.Code, rec.Body.String())
	}
}
