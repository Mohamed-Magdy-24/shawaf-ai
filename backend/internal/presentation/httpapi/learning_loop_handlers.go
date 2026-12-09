package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// The governed self-learning loop's transitions (design doc s.6,
// migration 00038). The review queue fills from the worker and empties by
// operator decision; this file is everything after that: the retrain
// trigger, the gold gate, promotion, the rollback watch, and the drift
// producer's ingestion. Two disciplines hold throughout:
//
//   - The pipeline (worker token) proposes; the server disposes. A gate
//     evaluation is recomputed here from the candidate's metrics and the
//     production model's recorded metrics — a caller cannot declare its
//     own candidate the winner.
//   - Promotion is an operator (admin) act that the store refuses
//     without a passing gate evaluation on record. No route in this file
//     deploys a model on the pipeline's say-so.

// Defaults for the loop's tuning knobs; each is overridable by env so an
// operator can retune without a rebuild.
const (
	defaultRetrainThreshold   = 50   // decided items of one class that trigger a retrain
	defaultRollbackMargin     = 0.05 // false-alarm rate rise over baseline that forces a rollback
	defaultRollbackMinSample  = 20   // verdicts needed before a rate is believed
	rollbackWindow            = 24 * time.Hour
	maxRetrainJobsListed      = 100
	maxGateClasses            = 128 // candidate_classes bound, mirrored from the review queue
	maxModelVersionLen        = 100 // learning_model_versions.version width
	maxDriftReasonLen         = 1000
	learningLoopActorPipeline = "edge-worker" // audit actor for pipeline-driven transitions
)

func learningRetrainThreshold() int {
	if v, err := strconv.Atoi(os.Getenv("EDGED_LEARNING_RETRAIN_THRESHOLD")); err == nil && v > 0 {
		return v
	}
	return defaultRetrainThreshold
}

func learningRollbackMargin() float64 {
	if v, err := strconv.ParseFloat(os.Getenv("EDGED_LEARNING_ROLLBACK_MARGIN"), 64); err == nil && v >= 0 && v <= 1 {
		return v
	}
	return defaultRollbackMargin
}

func learningRollbackMinSample() int {
	if v, err := strconv.Atoi(os.Getenv("EDGED_LEARNING_ROLLBACK_MIN_SAMPLE")); err == nil && v > 0 {
		return v
	}
	return defaultRollbackMinSample
}

// maybeTriggerRetrain evaluates the retrain trigger after a decision was
// recorded. It is best-effort by design: a trigger failure must never
// fail the operator's decision, which is already stored. When a job is
// enqueued the transition is audit-logged with the pipeline actor — the
// enqueue is a loop event, not something the deciding operator did.
func (s *Server) maybeTriggerRetrain(r *http.Request) {
	if s.learningLoop == nil {
		return
	}
	job, enqueued, err := s.learningLoop.MaybeEnqueueRetrain(r.Context(), learningRetrainThreshold(), time.Now().UTC())
	if err != nil || !enqueued {
		return
	}
	s.LogAuditAction(r.Context(), "", learningLoopActorPipeline, "LEARNING_RETRAIN_ENQUEUED", "learning", map[string]interface{}{
		"job_id": job.ID, "trigger_class": job.TriggerClass,
		"decided_count": job.DecidedCount, "threshold": job.Threshold,
	})
}

func retrainJobJSON(j ports.RetrainJob) map[string]interface{} {
	return map[string]interface{}{
		"id":                j.ID,
		"trigger_class":     j.TriggerClass,
		"decided_count":     j.DecidedCount,
		"threshold":         j.Threshold,
		"status":            j.Status,
		"candidate_version": strOrNil(j.CandidateVersion),
		"detail":            strOrNil(j.Detail),
		"created_at":        j.CreatedAt.UTC().Format(time.RFC3339),
		"claimed_at":        timeOrNil(j.ClaimedAt),
		"finished_at":       timeOrNil(j.FinishedAt),
	}
}

// handleLearningRetrainJobs answers GET /api/v1/learning/retrain-jobs:
// the loop's job history, newest first. Before the trigger ever fires
// the answer is an empty list — the honest state, never invented jobs.
func (s *Server) handleLearningRetrainJobs(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if requestClaims(r) == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	out := []interface{}{}
	if s.learningLoop == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"jobs": out})
		return
	}
	jobs, err := s.learningLoop.ListRetrainJobs(r.Context(), maxRetrainJobsListed)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the retrain jobs.", err)
		return
	}
	for _, j := range jobs {
		out = append(out, retrainJobJSON(j))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"jobs": out})
}

// handleEdgeRetrainCheck answers POST /api/v1/edge/learning/retrain-check:
// the training pipeline's scheduled trigger evaluation, the same one the
// decision handler runs inline. Idempotent — at most one open job ever
// exists, and the answer names it either way.
func (s *Server) handleEdgeRetrainCheck(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.learningLoop == nil {
		http.Error(w, `{"error":"learning loop unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	job, enqueued, err := s.learningLoop.MaybeEnqueueRetrain(r.Context(), learningRetrainThreshold(), time.Now().UTC())
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if enqueued {
		s.LogAuditAction(r.Context(), "", learningLoopActorPipeline, "LEARNING_RETRAIN_ENQUEUED", "learning", map[string]interface{}{
			"job_id": job.ID, "trigger_class": job.TriggerClass,
			"decided_count": job.DecidedCount, "threshold": job.Threshold,
		})
	}
	resp := map[string]interface{}{"enqueued": enqueued, "job": nil}
	if job.ID != "" {
		resp["job"] = retrainJobJSON(job)
	}
	s.writeJSON(w, http.StatusOK, resp)
}

// handleEdgeRetrainJob routes /api/v1/edge/learning/retrain-jobs/{id}/claim
// and .../finish: the pipeline claims the open job while it trains, then
// finishes it — on success naming the candidate version it produced,
// which registers the candidate for gate evaluation.
func (s *Server) handleEdgeRetrainJob(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	if len(parts) != 7 {
		http.Error(w, `{"error":"not found"}`, http.StatusNotFound)
		return
	}
	jobID, action := parts[5], parts[6]
	if _, err := uuid.Parse(jobID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if s.learningLoop == nil {
		http.Error(w, `{"error":"learning loop unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	now := time.Now().UTC()
	switch action {
	case "claim":
		job, err := s.learningLoop.ClaimRetrainJob(r.Context(), jobID, now)
		if errors.Is(err, ports.ErrRetrainJobNotOpen) {
			http.Error(w, `{"error":"retrain job is not open"}`, http.StatusConflict)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"job": retrainJobJSON(job)})
	case "finish":
		var req struct {
			OK               bool   `json:"ok"`
			CandidateVersion string `json:"candidate_version"`
			Detail           string `json:"detail"`
		}
		dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&req); err != nil {
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		if req.OK && (req.CandidateVersion == "" || len([]rune(req.CandidateVersion)) > maxModelVersionLen || hasControlChars(req.CandidateVersion)) {
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		if len([]rune(req.Detail)) > maxDriftReasonLen || hasControlChars(req.Detail) {
			http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
			return
		}
		job, err := s.learningLoop.FinishRetrainJob(r.Context(), jobID, req.OK, req.CandidateVersion, req.Detail, now)
		if errors.Is(err, ports.ErrRetrainJobNotOpen) {
			http.Error(w, `{"error":"retrain job is not open"}`, http.StatusConflict)
			return
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		if req.OK && req.CandidateVersion != "" {
			s.LogAuditAction(r.Context(), "", learningLoopActorPipeline, "LEARNING_CANDIDATE_REGISTERED", "learning", map[string]interface{}{
				"job_id": jobID, "candidate_version": req.CandidateVersion,
			})
		}
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"job": retrainJobJSON(job)})
	default:
		http.Error(w, `{"error":"not found"}`, http.StatusNotFound)
	}
}

// gateClassJSON renders one class of a gate evaluation for the wire: the
// candidate's metrics and the gate's per-class verdict.
func gateClassJSON(c ports.ClassGateMetric) map[string]interface{} {
	var precision, recall, passed interface{}
	if c.Precision != nil {
		precision = *c.Precision
	}
	if c.Recall != nil {
		recall = *c.Recall
	}
	if c.Passed != nil {
		passed = *c.Passed
	}
	return map[string]interface{}{
		"class": c.Class, "safety": c.Safety,
		"precision": precision, "recall": recall, "passed": passed,
	}
}

// validGateClasses enforces the wire bounds for a metrics submission:
// every entry names a class within the column width, marks whether it is
// a safety class, and carries metrics inside [0, 1] (a missing metric is
// allowed on the wire — the gate itself fails an incomplete safety
// class, so the refusal is recorded rather than hidden).
func validGateClasses(classes []ports.ClassGateMetric) bool {
	if len(classes) == 0 || len(classes) > maxGateClasses {
		return false
	}
	seen := map[string]bool{}
	for _, c := range classes {
		if c.Class == "" || len([]rune(c.Class)) > maxReviewClassLen || hasControlChars(c.Class) || seen[c.Class] {
			return false
		}
		seen[c.Class] = true
		for _, v := range []*float64{c.Precision, c.Recall} {
			if v != nil && (math.IsNaN(*v) || math.IsInf(*v, 0) || *v < 0 || *v > 1) {
				return false
			}
		}
	}
	return true
}

// handleEdgeGateEvaluation receives a trained candidate's gold-set
// metrics: POST /api/v1/edge/learning/gate-evaluations. The server —
// never the caller — computes the verdict with ports.GateCheck against
// the production model's recorded metrics and stores the evaluation
// immutably. A submission naming the current production version is a
// baseline registration instead: it records the deployed model's metrics
// so future candidates have something to beat, and evaluates nothing.
// The answer is the verdict; promotion is a separate, admin-only act.
func (s *Server) handleEdgeGateEvaluation(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.learningLoop == nil {
		http.Error(w, `{"error":"learning loop unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		CandidateVersion string                  `json:"candidate_version"`
		ArtifactRef      string                  `json:"artifact_ref"`
		Classes          []ports.ClassGateMetric `json:"classes"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 256<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if req.CandidateVersion == "" || len([]rune(req.CandidateVersion)) > maxModelVersionLen || hasControlChars(req.CandidateVersion) ||
		len([]rune(req.ArtifactRef)) > maxDriftReasonLen || hasControlChars(req.ArtifactRef) ||
		!validGateClasses(req.Classes) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	// A submitted "passed" verdict is meaningless — the gate computes
	// every verdict here — so strip it before the metrics are compared
	// or stored.
	for i := range req.Classes {
		req.Classes[i].Passed = nil
	}
	ctx := r.Context()
	now := time.Now().UTC()
	prodVersion, prodMetrics, hasProduction, err := s.learningLoop.ProductionMetrics(ctx)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if hasProduction && req.CandidateVersion == prodVersion {
		if err := s.learningLoop.RegisterBaseline(ctx, req.CandidateVersion, req.Classes, req.ArtifactRef, now); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(ctx, "", learningLoopActorPipeline, "LEARNING_BASELINE_REGISTERED", "learning", map[string]interface{}{
			"production_version": prodVersion,
		})
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"registered": true, "production_version": prodVersion})
		return
	}
	verdict := ports.GateCheck(req.Classes, prodMetrics, hasProduction)
	eval := ports.GateEvaluation{
		CandidateVersion:  req.CandidateVersion,
		ProductionVersion: prodVersion,
		Passed:            verdict.Passed,
		Detail:            verdict.Detail,
		Classes:           verdict.Classes,
	}
	if err := s.learningLoop.RecordGateEvaluation(ctx, eval, now); err != nil {
		if errors.Is(err, ports.ErrCandidateNotFound) {
			http.Error(w, `{"error":"candidate not registered"}`, http.StatusNotFound)
			return
		}
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.LogAuditAction(ctx, "", learningLoopActorPipeline, "LEARNING_GATE_EVALUATED", "learning", map[string]interface{}{
		"candidate_version": req.CandidateVersion, "production_version": prodVersion,
		"passed": verdict.Passed, "detail": verdict.Detail,
	})
	classes := make([]interface{}, 0, len(verdict.Classes))
	for _, c := range verdict.Classes {
		classes = append(classes, gateClassJSON(c))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"passed": verdict.Passed, "detail": verdict.Detail,
		"candidate_version": req.CandidateVersion, "production_version": strOrNil(prodVersion),
		"classes": classes,
	})
}

// falseAlarmBaseline measures the operator false-alarm rate over the
// window ending at now, aggregated across every active site: the
// baseline a promotion records and the rollback watch compares against.
// A rate is only quoted with its sample; below the minimum sample the
// rate is nil (unknown), never a fabricated zero.
func (s *Server) falseAlarmRate(r *http.Request, since, until time.Time) (*float64, int, error) {
	if s.learningLoop == nil {
		return nil, 0, nil
	}
	wrong, total := 0, 0
	for _, siteID := range s.getActiveSiteIDs(r.Context()) {
		w, t, err := s.learningLoop.FeedbackStats(r.Context(), siteID, since, until)
		if err != nil {
			return nil, 0, err
		}
		wrong += w
		total += t
	}
	if total < learningRollbackMinSample() {
		return nil, total, nil
	}
	rate := float64(wrong) / float64(total)
	return &rate, total, nil
}

// handleLearningPromote answers POST /api/v1/learning/models/promote
// (admin): the one road from gate-passed candidate to production. The
// store refuses a candidate with no passing gate evaluation against the
// current production version, so this handler cannot be talked into a
// silent deploy. On success the rollback watch opens, with the
// false-alarm baseline measured over the 24 h before the promotion.
func (s *Server) handleLearningPromote(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
		return
	}
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "admin required", nil)
		return
	}
	if s.learningLoop == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	var body struct {
		CandidateVersion string `json:"candidate_version"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 8<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil || body.CandidateVersion == "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return
	}
	now := time.Now().UTC()
	baseline, sample, err := s.falseAlarmRate(r, now.Add(-rollbackWindow), now)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not measure the false-alarm baseline.", err)
		return
	}
	state, err := s.learningLoop.PromoteCandidate(r.Context(), body.CandidateVersion, baseline, sample, now)
	if errors.Is(err, ports.ErrGateNotPassed) {
		s.writeError(w, http.StatusConflict, "GATE_NOT_PASSED", "This candidate has no passing gold-gate evaluation against the current production model.", nil)
		return
	}
	if errors.Is(err, ports.ErrCandidateNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "candidate model version not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not promote the candidate.", err)
		return
	}
	s.LogAuditAction(r.Context(), "", claims.UserID, "LEARNING_MODEL_PROMOTED", "learning", map[string]interface{}{
		"candidate_version": body.CandidateVersion, "previous_version": state.PreviousVersion,
		"rollback_baseline_sample": sample, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"production_version": state.ProductionVersion,
		"previous_version":   strOrNil(state.PreviousVersion),
		"deployed_at":        timeOrNil(state.ProductionDeployedAt),
		"rollback":           map[string]interface{}{"state": state.RollbackState, "detail": strOrNil(state.RollbackDetail)},
	})
}

// handleLearningRollback answers POST /api/v1/learning/models/rollback
// (admin): a manual revert to the previous production version, for when
// an operator sees a regression the watch has not caught yet.
func (s *Server) handleLearningRollback(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
		return
	}
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "admin required", nil)
		return
	}
	if s.learningLoop == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	var body struct {
		Reason string `json:"reason"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 8<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return
	}
	reason := strings.TrimSpace(body.Reason)
	if reason == "" {
		reason = "manual rollback by admin"
	}
	if len([]rune(reason)) > maxDriftReasonLen || hasControlChars(reason) {
		s.writeError(w, http.StatusBadRequest, "INVALID_REASON", "The reason is not valid.", nil)
		return
	}
	state, err := s.learningLoop.Rollback(r.Context(), reason, time.Now().UTC())
	if errors.Is(err, ports.ErrNoPreviousModel) {
		s.writeError(w, http.StatusConflict, "NO_PREVIOUS_MODEL", "There is no previous production model to roll back to.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not roll back the model.", err)
		return
	}
	s.LogAuditAction(r.Context(), "", claims.UserID, "LEARNING_MODEL_ROLLED_BACK", "learning", map[string]interface{}{
		"restored_version": state.ProductionVersion, "reason": reason, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"production_version": state.ProductionVersion,
		"deployed_at":        timeOrNil(state.ProductionDeployedAt),
		"rollback":           map[string]interface{}{"state": state.RollbackState, "detail": strOrNil(state.RollbackDetail)},
	})
}

// handleEdgeRollbackCheck answers POST /api/v1/edge/learning/rollback-check:
// the pipeline's scheduled watch over a fresh promotion's first 24 h.
// The server computes the live false-alarm rate itself from operator
// verdicts recorded since the deploy and compares it with the baseline
// recorded at promotion; a regression beyond the configured margin rolls
// the model back in the same call and audit-logs the transition with the
// pipeline actor. Every other outcome — not monitoring, window expired,
// too few verdicts to believe a rate, no regression — is reported with
// its reason and changes nothing.
func (s *Server) handleEdgeRollbackCheck(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.learningLoop == nil || s.learning == nil {
		http.Error(w, `{"error":"learning loop unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	ctx := r.Context()
	now := time.Now().UTC()
	answer := func(rolledBack bool, reason string, extra map[string]interface{}) {
		resp := map[string]interface{}{"rolled_back": rolledBack, "reason": reason}
		for k, v := range extra {
			resp[k] = v
		}
		s.writeJSON(w, http.StatusOK, resp)
	}
	state, has, err := s.learning.ModelState(ctx)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if !has || state.RollbackState != ports.RollbackStateMonitoring || state.ProductionDeployedAt == nil {
		answer(false, "no rollback watch is open", nil)
		return
	}
	deployedAt := *state.ProductionDeployedAt
	if now.After(deployedAt.Add(rollbackWindow)) {
		detail := "rollback window closed without a regression"
		if err := s.learningLoop.CloseRollbackWatch(ctx, detail, now); err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		s.LogAuditAction(ctx, "", learningLoopActorPipeline, "LEARNING_ROLLBACK_WATCH_CLOSED", "learning", map[string]interface{}{
			"production_version": state.ProductionVersion,
		})
		answer(false, "rollback window expired; watch closed", nil)
		return
	}
	live, sample, err := s.falseAlarmRate(r, deployedAt, now)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if live == nil {
		answer(false, "too few operator verdicts since deployment to judge the false-alarm rate",
			map[string]interface{}{"sample": sample})
		return
	}
	if state.RollbackBaselineRate == nil {
		answer(false, "no false-alarm baseline was recorded at promotion; regression cannot be judged",
			map[string]interface{}{"live_rate": *live, "sample": sample})
		return
	}
	baseline := *state.RollbackBaselineRate
	margin := learningRollbackMargin()
	if *live <= baseline+margin {
		answer(false, "false-alarm rate is within the regression margin",
			map[string]interface{}{"live_rate": *live, "baseline_rate": baseline, "sample": sample})
		return
	}
	detail := "false-alarm rate regressed within 24 h of deployment"
	after, err := s.learningLoop.Rollback(ctx, detail, now)
	if errors.Is(err, ports.ErrNoPreviousModel) {
		answer(false, "false-alarm rate regressed but no previous model exists to roll back to",
			map[string]interface{}{"live_rate": *live, "baseline_rate": baseline, "sample": sample})
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.LogAuditAction(ctx, "", learningLoopActorPipeline, "LEARNING_MODEL_ROLLED_BACK", "learning", map[string]interface{}{
		"restored_version": after.ProductionVersion, "reason": detail,
		"live_rate": *live, "baseline_rate": baseline, "sample": sample,
	})
	answer(true, detail, map[string]interface{}{
		"live_rate": *live, "baseline_rate": baseline, "sample": sample,
		"production_version": after.ProductionVersion,
	})
}

// handleEdgeDriftFlag receives one drift flag from the drift producer:
// POST /api/v1/edge/learning/drift-flags (worker token, per-site binding
// like the other ingestion routes). The flag names its site — the fix
// migration 00038 exists for — so model-status can scope it. The
// producer supplies the flag id, so a retry is a no-op. Like the other
// append-only ingestions, the stored row is the record; no audit entry.
func (s *Server) handleEdgeDriftFlag(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.learning == nil {
		http.Error(w, `{"error":"drift flag ingestion unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		ID         string    `json:"id"`
		SiteID     string    `json:"site_id"`
		CameraID   string    `json:"camera_id"`
		CameraName string    `json:"camera_name"`
		Reason     string    `json:"reason"`
		DetectedAt time.Time `json:"detected_at"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(req.ID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if _, err := uuid.Parse(req.SiteID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if req.CameraID == "" || len([]rune(req.CameraID)) > maxReviewCameraIDLen || hasControlChars(req.CameraID) ||
		len([]rune(req.CameraName)) > maxReviewCameraNameLen || hasControlChars(req.CameraName) ||
		req.Reason == "" || len([]rune(req.Reason)) > maxDriftReasonLen || hasControlChars(req.Reason) ||
		req.DetectedAt.IsZero() {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !enforceWorkerSiteScope(w, r, req.SiteID) {
		return
	}
	err := s.learning.InsertDriftFlag(r.Context(), ports.DriftFlag{
		ID: req.ID, SiteID: req.SiteID, CameraID: req.CameraID, CameraName: req.CameraName,
		Reason: req.Reason, DetectedAt: req.DetectedAt,
	})
	if errors.Is(err, ports.ErrNotFound) {
		http.Error(w, `{"error":"site not found"}`, http.StatusNotFound)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": true})
}
