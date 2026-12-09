package ports

import (
	"context"
	"errors"
	"time"
)

// Why a detection waits in the self-learning review queue.
const (
	ReviewReasonLowConfidence = "low_confidence" // the model was unsure; the inference was not trusted either way
	ReviewReasonSpotCheck     = "spot_check"     // a confident inference sampled so correct behaviour is reinforced too
)

// The recorded state of a review item. A decision maps the operator's
// verdict onto a status: correct -> confirmed, wrong -> rejected,
// corrected -> corrected.
const (
	ReviewStatusPending   = "pending"
	ReviewStatusConfirmed = "confirmed"
	ReviewStatusRejected  = "rejected"
	ReviewStatusCorrected = "corrected"
)

// Verdicts an operator can give on a queued detection. Correct and wrong
// match the violation-feedback vocabulary (ports.FeedbackCorrect /
// FeedbackWrong); corrected adds the class the operator picked instead.
const (
	ReviewVerdictCorrect   = "correct"
	ReviewVerdictWrong     = "wrong"
	ReviewVerdictCorrected = "corrected"
)

// ErrReviewItemAlreadyDecided reports a decision attempt on an item that
// already carries a different decision. Repeating the same decision is not
// an error: it returns the item unchanged, so a retried request is safe.
var ErrReviewItemAlreadyDecided = errors.New("review item already decided")

// ReviewItem is one queued detection: what the model predicted, how sure it
// was, why it was queued, and the operator's decision once one is recorded.
// SnapshotPath is the evidence-root-relative path of the captured frame
// ("" when the producer stored none).
type ReviewItem struct {
	ID               string
	SiteID           string
	CameraID         string
	CameraName       string
	PredictedClass   string
	Confidence       *float64
	Reason           string
	SnapshotPath     string
	CandidateClasses []string
	DetectedAt       time.Time
	Status           string
	CorrectedClass   string
	DecidedBy        string
	DecidedAt        *time.Time
}

// ReviewCounts tallies one site's review items by status.
type ReviewCounts struct {
	Pending   int
	Confirmed int
	Rejected  int
	Corrected int
}

// ClassGateMetric is the gold-set gate outcome for one class. Promotion
// requires the candidate to beat production on both precision and recall
// for every safety class; Passed is the gate's verdict for this class.
type ClassGateMetric struct {
	Class     string   `json:"class"`
	Safety    bool     `json:"safety"`
	Precision *float64 `json:"precision"`
	Recall    *float64 `json:"recall"`
	Passed    *bool    `json:"passed"`
}

// ModelState is the single governed-loop record: the production model, the
// candidate being evaluated, the gold-set gate outcome, the last retrain
// and the rollback watch. It is written by the training pipeline, never by
// an operator request; every field is empty until the pipeline records it.
type ModelState struct {
	ProductionVersion    string
	ProductionDeployedAt *time.Time
	CandidateVersion     string
	CandidateStatus      string
	CandidateTrainedAt   *time.Time
	GoldGatePassed       *bool
	GoldGateEvaluatedAt  *time.Time
	GoldGateClasses      []ClassGateMetric
	LastRetrainAt        *time.Time
	RollbackState        string
	RollbackDetail       string
	// PreviousVersion is the production version the current one replaced
	// — the rollback target (migration 00038). RollbackBaselineRate is
	// the operator false-alarm rate measured over the 24 h before the
	// current production model was promoted, over RollbackBaselineSample
	// verdicts; the rollback watch compares the live rate against it.
	PreviousVersion        string
	RollbackBaselineRate   *float64
	RollbackBaselineSample int
}

// DriftFlag is one camera whose confidence distribution shifted. It is
// flagged for recalibration before its inferences poison the feedback pool.
// SiteID records the site the camera belongs to (migration 00038): the
// drift producer reports it with every flag, and model-status scopes the
// flags it serves to the caller's sites. Flags recorded before 00038 have
// no site; they stay visible to admins only.
type DriftFlag struct {
	ID         string
	SiteID     string
	CameraID   string
	CameraName string
	Reason     string
	DetectedAt time.Time
}

// LearningStore keeps the review queue inside each site's tenant scope and
// the governed-loop record beside it.
type LearningStore interface {
	// InsertReviewItem stores one worker-reported review item under the
	// site's tenant scope. The worker supplies the item id, so a retried
	// delivery is a no-op: an id that already exists stores nothing twice
	// and is not an error. An unknown site returns ErrNotFound.
	InsertReviewItem(ctx context.Context, siteID string, item ReviewItem) error
	// PendingReviewItems lists a site's pending items, oldest first, capped
	// at limit, together with the site's total pending count.
	PendingReviewItems(ctx context.Context, siteID string, limit int) ([]ReviewItem, int, error)
	// FindReviewItem returns one item in the site, or ErrNotFound.
	FindReviewItem(ctx context.Context, siteID, itemID string) (ReviewItem, error)
	// DecideReviewItem records the decision on a pending item. Repeating
	// the same decision (same status and corrected class) returns the item
	// unchanged; a different decision on an already-decided item returns
	// ErrReviewItemAlreadyDecided; a missing item returns ErrNotFound.
	DecideReviewItem(ctx context.Context, siteID, itemID, status, correctedClass, decidedBy string, now time.Time) (ReviewItem, error)
	// ReviewCounts tallies the site's review items by status.
	ReviewCounts(ctx context.Context, siteID string) (ReviewCounts, error)
	// ModelState returns the governed-loop record; false when the training
	// pipeline has never recorded one.
	ModelState(ctx context.Context) (ModelState, bool, error)
	// InsertDriftFlag stores one drift flag reported by the drift
	// producer. The producer supplies the flag id, so a retried delivery
	// is a no-op. An unknown site returns ErrNotFound.
	InsertDriftFlag(ctx context.Context, flag DriftFlag) error
	// ActiveDriftFlags lists unresolved drift flags, newest first,
	// scoped to siteIDs. Since migration 00038 the flag table forces
	// row-level security, so flags with no recorded site are not visible
	// to the runtime role at all; includeUnscoped is retained for the
	// handler contract (admin callers) but cannot surface such rows —
	// an unscoped flag names a camera whose site is unknown and must
	// never cross tenants.
	ActiveDriftFlags(ctx context.Context, siteIDs []string, includeUnscoped bool) ([]DriftFlag, error)
}
