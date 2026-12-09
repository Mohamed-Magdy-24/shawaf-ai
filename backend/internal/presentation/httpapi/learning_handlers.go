package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// maxReviewQueueItems caps one queue response. The pending count stays
// authoritative even when the page is capped, so the tray badge is exact.
const maxReviewQueueItems = 200

// maxCorrectedClassLen matches the corrected_class column width.
const maxCorrectedClassLen = 100

// learningSites returns the sites whose review items the caller may see and
// decide: an admin sees every active site, an operator the sites in their
// claims (already narrowed to their allowed sites by the session
// middleware). An item outside these sites is reported as not found, so its
// existence is never revealed across tenants.
func (s *Server) learningSites(r *http.Request) []string {
	claims := requestClaims(r)
	if claims == nil {
		return nil
	}
	if claims.Role == "admin" {
		return s.getActiveSiteIDs(r.Context())
	}
	out := []string{}
	seen := map[string]bool{}
	for _, sid := range claims.SiteIDs {
		if _, err := uuid.Parse(sid); err == nil && !seen[sid] {
			seen[sid] = true
			out = append(out, sid)
		}
	}
	return out
}

func reviewItemJSON(it ports.ReviewItem) map[string]interface{} {
	classes := it.CandidateClasses
	if classes == nil {
		classes = []string{}
	}
	var confidence interface{}
	if it.Confidence != nil {
		confidence = *it.Confidence
	}
	return map[string]interface{}{
		"id":                it.ID,
		"detected_at":       it.DetectedAt.UTC().Format(time.RFC3339),
		"camera_id":         it.CameraID,
		"camera_name":       it.CameraName,
		"predicted_class":   it.PredictedClass,
		"confidence":        confidence,
		"reason":            it.Reason,
		"has_snapshot":      it.SnapshotPath != "",
		"candidate_classes": classes,
	}
}

func reviewDecisionJSON(it ports.ReviewItem) map[string]interface{} {
	m := reviewItemJSON(it)
	m["status"] = it.Status
	var corrected interface{}
	if it.CorrectedClass != "" {
		corrected = it.CorrectedClass
	}
	m["corrected_class"] = corrected
	m["decided_by"] = it.DecidedBy
	var decidedAt interface{}
	if it.DecidedAt != nil {
		decidedAt = it.DecidedAt.UTC().Format(time.RFC3339)
	}
	m["decided_at"] = decidedAt
	return m
}

// handleLearningReviewQueue answers GET /api/v1/learning/review-queue: the
// pending detections across every site the caller may access, oldest first.
// Until a producer queues detections the answer is an empty list with a zero
// count — the tray's honest state, never invented items.
func (s *Server) handleLearningReviewQueue(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if requestClaims(r) == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.learning == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"items": []interface{}{}, "pending_count": 0})
		return
	}
	items := []ports.ReviewItem{}
	pending := 0
	for _, siteID := range s.learningSites(r) {
		rows, count, err := s.learning.PendingReviewItems(r.Context(), siteID, maxReviewQueueItems)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not read the review queue.", err)
			return
		}
		pending += count
		items = append(items, rows...)
	}
	sort.SliceStable(items, func(i, j int) bool {
		if !items[i].DetectedAt.Equal(items[j].DetectedAt) {
			return items[i].DetectedAt.Before(items[j].DetectedAt)
		}
		return items[i].ID < items[j].ID
	})
	if len(items) > maxReviewQueueItems {
		items = items[:maxReviewQueueItems]
	}
	out := make([]interface{}, 0, len(items))
	for _, it := range items {
		out = append(out, reviewItemJSON(it))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"items": out, "pending_count": pending})
}

// handleLearningReviewItem routes /api/v1/learning/review-queue/{id}/...
func (s *Server) handleLearningReviewItem(w http.ResponseWriter, r *http.Request) {
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	if len(parts) != 6 {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown learning resource", nil)
		return
	}
	itemID := parts[4]
	if _, err := uuid.Parse(itemID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The review item id is not valid.", nil)
		return
	}
	switch parts[5] {
	case "decision":
		s.handleLearningDecision(w, r, itemID)
	case "snapshot":
		s.handleLearningSnapshot(w, r, itemID)
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown learning resource", nil)
	}
}

// findLearningItem locates one item among the caller's sites. A store
// failure is returned, never disguised as "not found".
func (s *Server) findLearningItem(r *http.Request, itemID string) (ports.ReviewItem, bool, error) {
	for _, siteID := range s.learningSites(r) {
		it, err := s.learning.FindReviewItem(r.Context(), siteID, itemID)
		if err == nil {
			return it, true, nil
		}
		if !errors.Is(err, ports.ErrNotFound) {
			return ports.ReviewItem{}, false, err
		}
	}
	return ports.ReviewItem{}, false, nil
}

// handleLearningDecision records the operator's verdict on one queued
// detection: POST /api/v1/learning/review-queue/{id}/decision with
// {"verdict": "correct" | "wrong" | "corrected", "corrected_class": "..."}.
// Repeating the same decision is a safe no-op; a different decision on an
// already-decided item is a conflict, never a silent overwrite.
func (s *Server) handleLearningDecision(w http.ResponseWriter, r *http.Request, itemID string) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "POST required", nil)
		return
	}
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.learning == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	var body struct {
		Verdict        string `json:"verdict"`
		Decision       string `json:"decision"`
		CorrectedClass string `json:"corrected_class"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 8<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&body); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_JSON", "The request body is not valid.", nil)
		return
	}
	verdict := strings.ToLower(strings.TrimSpace(body.Verdict))
	if verdict == "" {
		verdict = strings.ToLower(strings.TrimSpace(body.Decision))
	}
	status, ok := map[string]string{
		ports.ReviewVerdictCorrect:   ports.ReviewStatusConfirmed,
		ports.ReviewVerdictWrong:     ports.ReviewStatusRejected,
		ports.ReviewVerdictCorrected: ports.ReviewStatusCorrected,
	}[verdict]
	if !ok {
		s.writeError(w, http.StatusBadRequest, "INVALID_VERDICT", "The verdict must be \"correct\", \"wrong\" or \"corrected\".", nil)
		return
	}
	correctedClass := strings.TrimSpace(body.CorrectedClass)
	if verdict == ports.ReviewVerdictCorrected {
		if correctedClass == "" {
			s.writeError(w, http.StatusBadRequest, "CORRECTED_CLASS_REQUIRED", "A corrected verdict must name the corrected class.", nil)
			return
		}
		if len([]rune(correctedClass)) > maxCorrectedClassLen || hasControlChars(correctedClass) {
			s.writeError(w, http.StatusBadRequest, "INVALID_CORRECTED_CLASS", "The corrected class is not valid.", nil)
			return
		}
	} else if correctedClass != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_CORRECTED_CLASS", "A corrected class is only allowed with the \"corrected\" verdict.", nil)
		return
	}
	item, found, err := s.findLearningItem(r, itemID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the review item.", err)
		return
	}
	if !found {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "review item not found", nil)
		return
	}
	if verdict == ports.ReviewVerdictCorrected && len(item.CandidateClasses) > 0 {
		known := false
		for _, c := range item.CandidateClasses {
			if c == correctedClass {
				known = true
				break
			}
		}
		if !known {
			s.writeError(w, http.StatusBadRequest, "INVALID_CORRECTED_CLASS", "The corrected class is not one of the model's classes for this detection.", nil)
			return
		}
	}
	decided, err := s.learning.DecideReviewItem(r.Context(), item.SiteID, itemID, status, correctedClass, claims.UserID, time.Now().UTC())
	if errors.Is(err, ports.ErrReviewItemAlreadyDecided) {
		s.writeError(w, http.StatusConflict, "ALREADY_DECIDED", "This detection already has a different decision.", nil)
		return
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "review item not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not save the decision.", err)
		return
	}
	s.LogAuditAction(r.Context(), item.SiteID, claims.UserID, "LEARNING_REVIEW_DECISION", "learning", map[string]interface{}{
		"item_id": itemID, "verdict": verdict, "status": status, "corrected_class": correctedClass, "operator": claims.FullName,
	})
	// A recorded decision grows the feedback pool; when one class's pool
	// crosses the retrain threshold the trigger enqueues a retrain job.
	s.maybeTriggerRetrain(r)
	s.writeJSON(w, http.StatusOK, reviewDecisionJSON(decided))
}

// handleLearningSnapshot serves the captured frame of one queued detection:
// GET /api/v1/learning/review-queue/{id}/snapshot. Only the frame the item
// itself references is served, and only from inside that item's tenant
// folder — never a caller-selected path.
func (s *Server) handleLearningSnapshot(w http.ResponseWriter, r *http.Request, itemID string) {
	if r.Method != http.MethodGet {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if requestClaims(r) == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.learning == nil {
		http.NotFound(w, r)
		return
	}
	item, found, err := s.findLearningItem(r, itemID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the review item.", err)
		return
	}
	if !found || item.SnapshotPath == "" {
		http.NotFound(w, r)
		return
	}
	root, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, item.SiteID))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	clean := filepath.Clean(item.SnapshotPath)
	if filepath.IsAbs(clean) || strings.HasPrefix(clean, "..") {
		http.NotFound(w, r)
		return
	}
	full, err := filepath.EvalSymlinks(filepath.Join(s.evidenceDir, clean))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	if rel, err := filepath.Rel(root, full); err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "private, no-cache")
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(evidenceWriteWindow))
	http.ServeFile(w, r, full)
}

// Column widths and bounds from migration 00034, enforced at the door so
// a report the table would refuse earns a 400 here instead of a failed
// insert. The worker producer mirrors the same rules before sending.
const (
	maxReviewCameraIDLen   = 100 // camera_id VARCHAR(100)
	maxReviewCameraNameLen = 200 // camera_name VARCHAR(200)
	maxReviewClassLen      = 100 // predicted_class / corrected_class VARCHAR(100)
	maxReviewCandidates    = 128 // candidate_classes entries
)

// handleEdgeLearningReviewItem receives one queued detection from the
// learning producer (shared-secret auth): a low-confidence inference or
// a spot-check sample, with its evidence snapshot path and the model's
// other candidate classes. The worker supplies the item id, so a retry
// after a lost answer is a no-op — the store ignores the repeated id
// and the answer stays {"stored": true}. Like the production-snapshot
// ingestion, the stored row is the record; no audit entry is written.
func (s *Server) handleEdgeLearningReviewItem(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.learning == nil {
		http.Error(w, `{"error":"learning review ingestion unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		ID               string    `json:"id"`
		SiteID           string    `json:"site_id"`
		CameraID         string    `json:"camera_id"`
		CameraName       string    `json:"camera_name"`
		PredictedClass   string    `json:"predicted_class"`
		Confidence       *float64  `json:"confidence"`
		Reason           string    `json:"reason"`
		SnapshotPath     string    `json:"snapshot_path"`
		CandidateClasses []string  `json:"candidate_classes"`
		DetectedAt       time.Time `json:"detected_at"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !validLearningReviewItem(req.ID, req.SiteID, req.CameraID, req.CameraName, req.PredictedClass,
		req.Confidence, req.Reason, req.SnapshotPath, req.CandidateClasses, req.DetectedAt) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !enforceWorkerSiteScope(w, r, req.SiteID) {
		return
	}
	err := s.learning.InsertReviewItem(r.Context(), req.SiteID, ports.ReviewItem{
		ID: req.ID, SiteID: req.SiteID, CameraID: req.CameraID, CameraName: req.CameraName,
		PredictedClass: req.PredictedClass, Confidence: req.Confidence, Reason: req.Reason,
		SnapshotPath: req.SnapshotPath, CandidateClasses: req.CandidateClasses, DetectedAt: req.DetectedAt,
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

// validLearningReviewItem mirrors migration 00034's columns and CHECKs
// plus the snapshot handler's containment rule: a stored snapshot path
// is served only from inside the item's own tenant folder, so a path
// outside "<site_id>/" could never be served and is refused here.
func validLearningReviewItem(id, siteID, cameraID, cameraName, predictedClass string, confidence *float64, reason, snapshotPath string, candidates []string, detectedAt time.Time) bool {
	if _, err := uuid.Parse(id); err != nil {
		return false
	}
	if _, err := uuid.Parse(siteID); err != nil {
		return false
	}
	// camera_id / camera_name carry only the columns' width limits: the
	// producer's contract checks nothing more for them, and an ingestion
	// door must never refuse a report the producer considers valid.
	if len([]rune(cameraID)) > maxReviewCameraIDLen {
		return false
	}
	if len([]rune(cameraName)) > maxReviewCameraNameLen {
		return false
	}
	if predictedClass == "" || len([]rune(predictedClass)) > maxReviewClassLen || hasControlChars(predictedClass) {
		return false
	}
	if confidence == nil || math.IsNaN(*confidence) || math.IsInf(*confidence, 0) || *confidence < 0 || *confidence > 1 {
		return false
	}
	if reason != ports.ReviewReasonLowConfidence && reason != ports.ReviewReasonSpotCheck {
		return false
	}
	if !validReviewSnapshotPath(snapshotPath, siteID) {
		return false
	}
	if len(candidates) > maxReviewCandidates {
		return false
	}
	for _, c := range candidates {
		if c == "" || len([]rune(c)) > maxReviewClassLen || hasControlChars(c) {
			return false
		}
	}
	return !detectedAt.IsZero()
}

// validReviewSnapshotPath accepts "" (the producer stored no frame) or a
// relative evidence path under the item's own site folder — the only
// shape handleLearningSnapshot will ever serve.
func validReviewSnapshotPath(path, siteID string) bool {
	if path == "" {
		return true
	}
	if strings.HasPrefix(path, "/") || strings.Contains(path, "\\") {
		return false
	}
	for _, seg := range strings.Split(path, "/") {
		if seg == ".." {
			return false
		}
	}
	return strings.HasPrefix(path, siteID+"/")
}

func strOrNil(v string) interface{} {
	if v == "" {
		return nil
	}
	return v
}

func timeOrNil(t *time.Time) interface{} {
	if t == nil {
		return nil
	}
	return t.UTC().Format(time.RFC3339)
}

// handleLearningModelStatus answers GET /api/v1/learning/model-status: the
// governed loop's state — production and candidate versions, the gold-set
// gate, the feedback pool counted from recorded decisions, the rollback
// watch and the drift flags. Nothing is invented: before the training
// pipeline records anything, versions and metrics are null and counts zero.
func (s *Server) handleLearningModelStatus(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if requestClaims(r) == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	out := map[string]interface{}{
		"production":      map[string]interface{}{"version": nil, "deployed_at": nil},
		"candidate":       map[string]interface{}{"version": nil, "status": nil, "trained_at": nil},
		"gold_gate":       map[string]interface{}{"passed": nil, "evaluated_at": nil, "classes": []interface{}{}},
		"last_retrain_at": nil,
		"rollback":        map[string]interface{}{"state": nil, "detail": nil},
		"feedback_pool":   map[string]interface{}{"confirmed": 0, "rejected": 0},
		"drift_flags":     []interface{}{},
	}
	if s.learning == nil {
		s.writeJSON(w, http.StatusOK, out)
		return
	}
	ctx := r.Context()
	// The feedback pool is counted from the decisions recorded in the sites
	// the caller may access: confirmed counts verified positives (confirmed
	// plus corrected), rejected the hard negatives.
	confirmed, rejected := 0, 0
	for _, siteID := range s.learningSites(r) {
		counts, err := s.learning.ReviewCounts(ctx, siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not read the feedback pool.", err)
			return
		}
		confirmed += counts.Confirmed + counts.Corrected
		rejected += counts.Rejected
	}
	out["feedback_pool"] = map[string]interface{}{"confirmed": confirmed, "rejected": rejected}
	state, has, err := s.learning.ModelState(ctx)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the model status.", err)
		return
	}
	if has {
		out["production"] = map[string]interface{}{
			"version":     strOrNil(state.ProductionVersion),
			"deployed_at": timeOrNil(state.ProductionDeployedAt),
		}
		out["candidate"] = map[string]interface{}{
			"version":    strOrNil(state.CandidateVersion),
			"status":     strOrNil(state.CandidateStatus),
			"trained_at": timeOrNil(state.CandidateTrainedAt),
		}
		classes := make([]interface{}, 0, len(state.GoldGateClasses))
		for _, c := range state.GoldGateClasses {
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
			classes = append(classes, map[string]interface{}{
				"class": c.Class, "safety": c.Safety, "precision": precision, "recall": recall, "passed": passed,
			})
		}
		var gatePassed interface{}
		if state.GoldGatePassed != nil {
			gatePassed = *state.GoldGatePassed
		}
		out["gold_gate"] = map[string]interface{}{
			"passed": gatePassed, "evaluated_at": timeOrNil(state.GoldGateEvaluatedAt), "classes": classes,
		}
		out["last_retrain_at"] = timeOrNil(state.LastRetrainAt)
		var baselineRate interface{}
		if state.RollbackBaselineRate != nil {
			baselineRate = *state.RollbackBaselineRate
		}
		out["rollback"] = map[string]interface{}{
			"state": strOrNil(state.RollbackState), "detail": strOrNil(state.RollbackDetail),
			"previous_version": strOrNil(state.PreviousVersion),
			"baseline_rate":    baselineRate, "baseline_sample": state.RollbackBaselineSample,
		}
	}
	// Drift flags name cameras (id + display name) and, since migration
	// 00038, record the site each camera belongs to: the flags are scoped
	// to the caller's sites exactly like the feedback pool above. (The
	// security pass served them to admins only while the table carried
	// no site_id and the flags could not be scoped at all.) Flags from
	// before 00038 have no recorded site and stay admin-only — an
	// unscoped flag must never cross tenants.
	claims := requestClaims(r)
	flags, err := s.learning.ActiveDriftFlags(ctx, s.learningSites(r), claims != nil && claims.Role == "admin")
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the drift flags.", err)
		return
	}
	drift := make([]interface{}, 0, len(flags))
	for _, f := range flags {
		drift = append(drift, map[string]interface{}{
			"site_id": strOrNil(f.SiteID), "camera_id": f.CameraID, "camera_name": f.CameraName,
			"reason": f.Reason, "detected_at": f.DetectedAt.UTC().Format(time.RFC3339),
		})
	}
	out["drift_flags"] = drift
	s.writeJSON(w, http.StatusOK, out)
}
