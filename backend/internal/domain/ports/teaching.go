package ports

import (
	"context"
	"time"
)

// Teaching is how the operator trains Shawaf on anything, not only on
// detections the model already queued: define a class in plain words,
// attach examples (uploaded photos or evidence frames) with boxes, assign
// the class to zones/cameras with an action, and watch readiness counts
// before a retrain. Examples enter the same governed loop as review
// decisions — approved examples are training evidence, gold-split
// examples are evaluation only and never train.

const (
	TeachingKindObject    = "object"    // a thing to detect/count
	TeachingKindViolation = "violation" // a state that raises a violation
	TeachingKindCount     = "count"     // a thing to count at a point/zone

	TeachingStatusDraft    = "draft"
	TeachingStatusActive   = "active"
	TeachingStatusArchived = "archived"

	ExampleSourceUpload   = "upload"
	ExampleSourceReview   = "review_item"
	ExampleSourceEvidence = "evidence"

	ExampleSplitUnassigned = "unassigned"
	ExampleSplitTrain      = "train"
	ExampleSplitGold       = "gold" // evaluation only, never trained on

	ExamplePending  = "pending"
	ExampleApproved = "approved"
	ExampleRejected = "rejected"

	AssignTargetZone   = "zone"
	AssignTargetCamera = "camera"
	AssignTargetSite   = "site"

	AssignActionWatch     = "watch"     // detect and record
	AssignActionCount     = "count"     // detect and count
	AssignActionViolation = "violation" // detect and raise a violation
	AssignActionIgnore    = "ignore"    // explicitly do not act here
)

// TeachingClass is one operator-defined thing to learn. Slug is the stable
// machine name (unique per site); DisplayName/Synonyms are what chat and
// the UI match on. Definition/CountsWhen/DoesNotCount are the operator's
// own words — they are documentation for annotators and the gold gate,
// never silently turned into rules.
type TeachingClass struct {
	ID           string
	SiteID       string
	Slug         string
	DisplayName  string
	Kind         string
	Definition   string
	CountsWhen   string
	DoesNotCount string
	Synonyms     []string
	Safety       bool // safety classes must pass the gold gate to promote
	Status       string
	CreatedBy    string
	CreatedAt    time.Time
	UpdatedAt    time.Time
}

// TeachingBox is one normalized (0..1) box on an example image.
type TeachingBox struct {
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	Width  float64 `json:"width"`
	Height float64 `json:"height"`
}

// TeachingExample is one labelled image for a class. MediaPath is
// evidence-root-relative; SHA256 dedupes re-uploads of the same photo.
type TeachingExample struct {
	ID        string
	SiteID    string
	ClassID   string
	Source    string
	MediaPath string
	SHA256    string
	Boxes     []TeachingBox
	Split     string
	Status    string
	Note      string
	CreatedBy string
	CreatedAt time.Time
}

// ClassAssignment binds a taught class to where it applies and what
// happens when it is seen. TargetID is a zone/camera id, or "" for site.
type ClassAssignment struct {
	ID         string
	SiteID     string
	ClassID    string
	TargetKind string
	TargetID   string
	Action     string
	Severity   string // routine|elevated|critical, violation action only
	Enabled    bool
	CreatedBy  string
	CreatedAt  time.Time
}

// ClassReadiness tallies one class's examples so the operator can see,
// before requesting a retrain, whether there is enough approved evidence
// and a gold set to judge the result. Ready is computed by the handler
// from the retrain threshold, never stored.
type ClassReadiness struct {
	ClassID       string
	Slug          string
	DisplayName   string
	ApprovedTrain int
	ApprovedGold  int
	Pending       int
	Rejected      int
	Assignments   int
}

// AssistantAction is a chat-proposed write awaiting operator confirmation.
// Single-use and expiring: ConfirmAssistantAction only succeeds once,
// before ExpiresAt, for the actor who proposed it.
type AssistantAction struct {
	ID        string
	SiteID    string
	ActorID   string
	Intent    string
	Summary   string
	Params    map[string]interface{}
	Status    string // proposed|executed|rejected|expired
	ExpiresAt time.Time
	CreatedAt time.Time
}

// TeachingStore keeps teaching data inside each site's tenant scope.
type TeachingStore interface {
	ListTeachingClasses(ctx context.Context, siteID string) ([]TeachingClass, error)
	// CreateTeachingClass returns ErrConflict when the slug is taken.
	CreateTeachingClass(ctx context.Context, c TeachingClass) (TeachingClass, error)
	UpdateTeachingClass(ctx context.Context, siteID, classID string, c TeachingClass) (TeachingClass, error)
	DeleteTeachingClass(ctx context.Context, siteID, classID string) error

	ListTeachingExamples(ctx context.Context, siteID, classID string, limit int) ([]TeachingExample, error)
	// AddTeachingExample returns ErrConflict on a duplicate SHA256 in the class.
	AddTeachingExample(ctx context.Context, e TeachingExample) (TeachingExample, error)
	UpdateTeachingExample(ctx context.Context, siteID, exampleID, split, status string) (TeachingExample, error)
	DeleteTeachingExample(ctx context.Context, siteID, exampleID string) error

	ListClassAssignments(ctx context.Context, siteID string) ([]ClassAssignment, error)
	// PutClassAssignment creates or replaces the (class,target,action) row.
	PutClassAssignment(ctx context.Context, a ClassAssignment) (ClassAssignment, error)
	DeleteClassAssignment(ctx context.Context, siteID, assignmentID string) error

	TeachingReadiness(ctx context.Context, siteID string) ([]ClassReadiness, error)

	CreateAssistantAction(ctx context.Context, a AssistantAction) (AssistantAction, error)
	// ClaimAssistantAction atomically moves proposed->executed for the same
	// actor before expiry; ErrNotFound when missing, already used, expired,
	// or proposed by someone else (existence is not revealed).
	ClaimAssistantAction(ctx context.Context, siteID, actionID, actorID string, now time.Time) (AssistantAction, error)
	RejectAssistantAction(ctx context.Context, siteID, actionID, actorID string) error
}
