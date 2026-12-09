package ports

import (
	"context"
	"errors"
	"time"
)

// The governed loop's moving parts (design doc s.6, migration 00038): a
// retrain is triggered when the decided feedback pool for one class grows
// past a threshold; the trained candidate is registered as a model
// version; the gold gate compares its frozen-gold-set metrics against the
// deployed model's recorded metrics and only a win is promotable; a
// promotion swaps the deploy pointer and opens a 24 h rollback watch
// against the false-alarm baseline recorded at promotion time. Every
// transition is a store operation behind an authenticated route and is
// audit-logged by the handler that performs it — there is no path that
// deploys a model without a passing gate evaluation on record.

// Retrain job lifecycle: queued by the trigger, claimed by the training
// pipeline while it works, then done (a candidate was registered) or
// failed. At most one job is open (queued or claimed) at a time.
const (
	RetrainJobQueued  = "queued"
	RetrainJobClaimed = "claimed"
	RetrainJobDone    = "done"
	RetrainJobFailed  = "failed"
)

// Model version lifecycle in the registry: a registered candidate, the
// one production version, and the two ways a version leaves production —
// retired (replaced by a promoted candidate) or rolled back (the
// rollback watch or an admin reverted to the previous version).
const (
	ModelVersionCandidate  = "candidate"
	ModelVersionProduction = "production"
	ModelVersionRetired    = "retired"
	ModelVersionRolledBack = "rolled_back"
)

// Candidate statuses recorded on the model-state record as a candidate
// moves through the loop (the vocabulary migration 00034 allows).
const (
	CandidateStatusTraining   = "training"
	CandidateStatusEvaluating = "evaluating"
	CandidateStatusGatePassed = "gate_passed"
	CandidateStatusGateFailed = "gate_failed"
	CandidateStatusPromoted   = "promoted"
	CandidateStatusRejected   = "rejected"
)

// Rollback watch states on the model-state record (migration 00034's
// vocabulary): no watch, the first-24 h watch after a promotion, and the
// terminal state after a rollback happened.
const (
	RollbackStateNone       = "none"
	RollbackStateMonitoring = "monitoring"
	RollbackStateRolledBack = "rolled_back"
)

var (
	// ErrRetrainJobNotOpen reports a claim/finish against a job that is
	// not in the state the operation needs (already claimed, finished,
	// or unknown — the store does not distinguish, so existence of a job
	// is not leaked across the edge boundary).
	ErrRetrainJobNotOpen = errors.New("retrain job is not open")
	// ErrGateNotPassed reports a promotion attempt for a candidate with
	// no passing gate evaluation on record. The gate is the only road to
	// production; this error is that road being closed.
	ErrGateNotPassed = errors.New("candidate has no passing gold-gate evaluation")
	// ErrCandidateNotFound reports a promotion/gate operation naming a
	// version the registry does not hold as a candidate.
	ErrCandidateNotFound = errors.New("candidate model version not found")
	// ErrNoPreviousModel reports a rollback when no earlier production
	// version exists to roll back to.
	ErrNoPreviousModel = errors.New("no previous production model to roll back to")
)

// RetrainJob is one triggered retrain: the class whose decided feedback
// pool crossed the threshold, how large the pool was, and the threshold
// in force. CandidateVersion is set when the job finishes with a trained
// candidate registered.
type RetrainJob struct {
	ID               string
	TriggerClass     string
	DecidedCount     int
	Threshold        int
	Status           string
	CandidateVersion string
	Detail           string
	CreatedAt        time.Time
	ClaimedAt        *time.Time
	FinishedAt       *time.Time
}

// ModelVersion is one registry entry: a trained model, its gold-set
// metrics (the same ClassGateMetric shape the gate records), and where
// it stands in the deploy lifecycle.
type ModelVersion struct {
	Version     string
	Status      string
	ArtifactRef string
	Metrics     []ClassGateMetric
	TrainedAt   *time.Time
	DeployedAt  *time.Time
}

// GateEvaluation is the immutable record of one gold-gate verdict: the
// candidate's per-class metrics with the gate's per-class verdicts, the
// production version they were compared against ("" for a bootstrap
// evaluation with no production model recorded), and the overall pass.
type GateEvaluation struct {
	ID                string
	CandidateVersion  string
	ProductionVersion string
	Passed            bool
	Detail            string
	Classes           []ClassGateMetric
	CreatedAt         time.Time
}

// GateVerdict is the gold gate's decision for one candidate, computed by
// GateCheck from the candidate's metrics and the production model's
// recorded metrics. Classes carries the candidate's metrics with the
// per-class Passed verdict filled in.
type GateVerdict struct {
	Passed  bool
	Detail  string
	Classes []ClassGateMetric
}

// SafetyClasses is the canonical set of safety classes — the classes
// whose gold-set performance decides promotion (the PPE/violation
// classes of annotation/classes.yaml). The gate takes safety from this
// list, never from a caller's say-so: a submission cannot demote a
// safety class to informational, nor omit one and be judged without it.
var SafetyClasses = []string{"person_no_hairnet", "person_no_mask", "person_smoking"}

// IsSafetyClass reports whether a class name is one of the canonical
// safety classes.
func IsSafetyClass(name string) bool {
	for _, s := range SafetyClasses {
		if s == name {
			return true
		}
	}
	return false
}

// GateCheck applies the promotion rule of design doc s.6: the candidate
// must beat the production model on BOTH precision and recall for every
// safety class. "Beat" is governed strictly — no safety class may regress
// on either metric, and at least one safety class must strictly improve
// on at least one metric, so an identical twin is not a win and is never
// promoted. Every canonical safety class must be evaluated: one missing
// from the submission, or with no production baseline, fails the gate —
// there is nothing to beat, and guessing is not governing. Non-safety
// classes are reported with their per-class verdict but never decide the
// gate. With no production model at all (bootstrap), the gate passes on
// the candidate's safety metrics being present and complete — the first
// deployment cannot beat a model that does not exist, and the evaluation
// is recorded as a bootstrap so the exception is auditable, not silent.
func GateCheck(candidate, production []ClassGateMetric, hasProduction bool) GateVerdict {
	prod := map[string]ClassGateMetric{}
	for _, m := range production {
		prod[m.Class] = m
	}
	cand := map[string]ClassGateMetric{}
	out := make([]ClassGateMetric, 0, len(candidate)+len(SafetyClasses))
	for _, c := range candidate {
		m := c
		m.Safety = IsSafetyClass(c.Class)
		cand[c.Class] = m
		if !m.Safety {
			if p, ok := prod[c.Class]; ok && c.Precision != nil && c.Recall != nil && p.Precision != nil && p.Recall != nil {
				passed := *c.Precision >= *p.Precision && *c.Recall >= *p.Recall
				m.Passed = &passed
			}
			out = append(out, m)
		}
	}
	improved := false
	failure := ""
	for _, name := range SafetyClasses {
		c, ok := cand[name]
		if !ok {
			f := false
			out = append(out, ClassGateMetric{Class: name, Safety: true, Passed: &f})
			if failure == "" {
				failure = "safety class " + name + " was not evaluated"
			}
			continue
		}
		m := c
		f := false
		switch {
		case c.Precision == nil || c.Recall == nil:
			m.Passed = &f
			if failure == "" {
				failure = "safety class " + name + " has no complete gold metrics"
			}
		case !hasProduction:
			t := true
			m.Passed = &t
		default:
			p, hasBase := prod[name]
			if !hasBase || p.Precision == nil || p.Recall == nil {
				m.Passed = &f
				if failure == "" {
					failure = "no production baseline recorded for safety class " + name
				}
				break
			}
			passed := *c.Precision >= *p.Precision && *c.Recall >= *p.Recall
			if *c.Precision > *p.Precision || *c.Recall > *p.Recall {
				improved = true
			}
			m.Passed = &passed
			if !passed && failure == "" {
				failure = "candidate does not beat production on safety class " + name
			}
		}
		out = append(out, m)
	}
	switch {
	case failure != "":
		return GateVerdict{Passed: false, Detail: failure, Classes: out}
	case !hasProduction:
		return GateVerdict{Passed: true, Detail: "bootstrap evaluation: no production model recorded", Classes: out}
	case !improved:
		return GateVerdict{Passed: false, Detail: "candidate matches production on every safety class; a tie is not a win", Classes: out}
	}
	return GateVerdict{Passed: true, Detail: "candidate beats production on every safety class", Classes: out}
}

// LearningLoopStore is the governed loop's storage: retrain jobs, the
// model registry, gate evaluations, promotions and rollbacks, and the
// operator-verdict statistics the rollback watch is computed from. The
// model records are global (models are not per-site); the verdict
// statistics are read inside each site's tenant scope like every other
// site-bound table.
type LearningLoopStore interface {
	// MaybeEnqueueRetrain evaluates the retrain trigger once: it counts
	// decided review items per effective class (the corrected class when
	// an operator corrected the label, else the predicted class) decided
	// since the later of the last recorded retrain and the newest job's
	// creation, and — when the largest class pool has reached threshold
	// and no job is open — enqueues one job for that class. The second
	// result reports whether a job was enqueued; a job returned with
	// false is the open job that already exists. Safe to call on every
	// decision and on a schedule: the partial unique index on open jobs
	// makes concurrent triggers store exactly one job.
	MaybeEnqueueRetrain(ctx context.Context, threshold int, now time.Time) (RetrainJob, bool, error)
	// ListRetrainJobs lists jobs, newest first, capped at limit.
	ListRetrainJobs(ctx context.Context, limit int) ([]RetrainJob, error)
	// ClaimRetrainJob moves a queued job to claimed. A job that is not
	// queued returns ErrRetrainJobNotOpen.
	ClaimRetrainJob(ctx context.Context, jobID string, now time.Time) (RetrainJob, error)
	// FinishRetrainJob closes a claimed job. On success with a candidate
	// version it registers the candidate in the model registry (metrics
	// arrive later, with the gate evaluation) and records the candidate
	// and the retrain time on the model-state record.
	FinishRetrainJob(ctx context.Context, jobID string, ok bool, candidateVersion, detail string, now time.Time) (RetrainJob, error)
	// ProductionMetrics returns the deployed model's version and its
	// recorded gold metrics; false when no production model is recorded.
	ProductionMetrics(ctx context.Context) (string, []ClassGateMetric, bool, error)
	// RecordGateEvaluation stores one gate evaluation immutably and
	// reflects its verdict on the model-state record (candidate status
	// gate_passed / gate_failed, gate classes, evaluation time). The
	// candidate's metrics are written onto its registry row. A candidate
	// version the registry does not hold returns ErrCandidateNotFound.
	RecordGateEvaluation(ctx context.Context, eval GateEvaluation, now time.Time) error
	// RegisterBaseline records the metrics of the version that is
	// already in production (the model deployed before this loop
	// existed), so future candidates have a baseline to beat. It refuses
	// a version that is not the recorded production version.
	RegisterBaseline(ctx context.Context, version string, metrics []ClassGateMetric, artifactRef string, now time.Time) error
	// PromoteCandidate swaps the deploy pointer to a gate-passed
	// candidate: the registry statuses, the model-state record (previous
	// version, deploy time, rollback watch opened with the supplied
	// false-alarm baseline) all move in one transaction. A candidate
	// without a passing gate evaluation on record returns
	// ErrGateNotPassed; an unknown candidate returns
	// ErrCandidateNotFound.
	PromoteCandidate(ctx context.Context, candidateVersion string, baselineRate *float64, baselineSample int, now time.Time) (ModelState, error)
	// Rollback reverts production to the previous version, marking the
	// reverted version rolled back and closing the watch with the given
	// detail. No previous version returns ErrNoPreviousModel.
	Rollback(ctx context.Context, detail string, now time.Time) (ModelState, error)
	// CloseRollbackWatch ends a monitoring window that expired without a
	// regression (state back to none, detail kept for the record).
	CloseRollbackWatch(ctx context.Context, detail string, now time.Time) error
	// FeedbackStats counts operator verdicts on violations in one site
	// inside [since, until): wrong verdicts (false alarms) and the total
	// verdict count. It is the rollback watch's raw signal.
	FeedbackStats(ctx context.Context, siteID string, since, until time.Time) (wrong int, total int, err error)
}
