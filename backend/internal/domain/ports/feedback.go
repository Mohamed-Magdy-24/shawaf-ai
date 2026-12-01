package ports

import (
	"context"
	"time"
)

// Verdicts an operator can give on an alarm.
const (
	FeedbackCorrect = "correct"
	FeedbackWrong   = "wrong"
)

// ViolationFeedback is one operator's verdict on one violation.
type ViolationFeedback struct {
	ViolationID, SiteID, Verdict, Note, Actor string
	UpdatedAt                                 time.Time
}

// FeedbackSource says where an effective verdict came from.
const (
	FeedbackFromOperator = "operator"  // the operator pressed Correct or Wrong
	FeedbackFromDismiss  = "dismissed" // no verdict was given, but the alarm was dismissed as a false positive
)

// FeedbackRow is one alarm in the retraining export. Verdict is empty for an alarm that is only
// listed because the model was unsure about it.
type FeedbackRow struct {
	ViolationID, Type, CameraID, SnapshotPath string
	Verdict, Source                           string
	Confidence                                *float32
	Uncertain                                 bool
	CreatedAt                                 time.Time
}

// FeedbackExportFilter bounds an export. UncertainBelow is a confidence limit; nil lists no uncertain alarms.
type FeedbackExportFilter struct {
	Since          time.Time
	UncertainBelow *float32
	Limit          int
}

// FeedbackTypeStats counts the verdicts for one rule type.
type FeedbackTypeStats struct {
	Type                     string
	Correct, Wrong, Reviewed int
	Total                    int
}

// FeedbackStore keeps operator verdicts inside one site's tenant scope.
type FeedbackStore interface {
	// SetViolationFeedback creates or replaces the verdict. ErrNotFound when the violation is not in the site.
	SetViolationFeedback(ctx context.Context, siteID, violationID, verdict, note, actor string, now time.Time) (ViolationFeedback, error)
	GetViolationFeedback(ctx context.Context, siteID, violationID string) (ViolationFeedback, bool, error)
	// FeedbackSummary counts verdicts per rule type for violations created since the given time (zero = all).
	// A dismissed alarm with no verdict counts as wrong.
	FeedbackSummary(ctx context.Context, siteID string, since time.Time) ([]FeedbackTypeStats, error)
	// FeedbackExportRows lists the alarms that carry a verdict (or a dismissal) and, when asked, the uncertain ones.
	FeedbackExportRows(ctx context.Context, siteID string, f FeedbackExportFilter) ([]FeedbackRow, error)
}

// CleanFrameSuffix names the unmarked camera frame the worker stores next to each evidence snapshot.
// The snapshot itself carries drawn marks, so only this file is fit for training.
const CleanFrameSuffix = ".clean.jpg"

// CleanFramePath is the evidence path of the unmarked frame that belongs to a snapshot path ("" for no snapshot).
func CleanFramePath(snapshot string) string {
	if snapshot == "" {
		return ""
	}
	for i := len(snapshot) - 1; i >= 0 && snapshot[i] != '/'; i-- {
		if snapshot[i] == '.' {
			return snapshot[:i] + CleanFrameSuffix
		}
	}
	return snapshot + CleanFrameSuffix
}
