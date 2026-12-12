package ports

import (
	"context"
	"errors"
	"time"
)

// How a violation came to carry a person's identity. Auto attributions are
// written by the edge matcher; manual ones by an operator. An automatic
// attribution never overwrites an existing one of either source — identity
// corrections are operator actions, so a wrong match stays visible until a
// person fixes it.
const (
	PersonMatchAuto   = "auto"
	PersonMatchManual = "manual"
)

// ErrPersonExists reports an enrollment whose business id is already
// enrolled in the site. Business ids are the operator's own ids for
// people; two registry rows sharing one would make every attribution
// ambiguous, so the second enrollment is refused, never merged.
var ErrPersonExists = errors.New("person business id already enrolled in this site")

// Person is one enrolled registry entry. The face embedding is not part of
// the struct: it is stored sealed, is write-only through the API, and only
// its presence is ever reported (HasEmbedding). ViolationCount is the
// person's all-time attributed-violation count, filled by the store's
// person reads (0 when a read does not compute it).
type Person struct {
	ID             string
	SiteID         string
	BusinessID     string
	FullName       string
	PhotoID        string // "" until a photo is enrolled
	HasEmbedding   bool
	EnrolledBy     string
	ViolationCount int
	// RoleID is the person's one role (migration 00040). On enrollment an
	// empty RoleID means the site's seeded Worker role — the restrictive
	// default, so a forgotten choice fails closed. RoleName and
	// RoleIsSystem are filled by person reads for display.
	RoleID       string
	RoleName     string
	RoleIsSystem bool
	CreatedAt    time.Time
	UpdatedAt    time.Time
}

// RegistryEmbedding is one person's sealed face embedding, served only to
// the site's edge agents by the registry sync (never to operators): the
// sync handler opens EmbeddingEnc and re-encodes the vector for the wire.
type RegistryEmbedding struct {
	PersonID     string // registry id (UUID)
	BusinessID   string
	FullName     string
	RoleID       string
	EmbeddingEnc string
}

// PersonDwellSummary is one person's dwell totals across the site's dwell
// doors: how often, how long in total, how often over a door's threshold,
// and the single longest stay.
type PersonDwellSummary struct {
	Visits        int
	TotalSec      int64
	OverThreshold int
	// OverLimit counts stays over the person's role dwell limit
	// (slice 6); legacy episodes without a verdict count their
	// door-threshold flag, so the two agree until roles diverge.
	OverLimit  int
	LongestSec int64
}

// PersonDwellEpisode is one completed dwell episode of one person, with
// the door's display name resolved from the floor plan ("" when the door
// no longer exists).
type PersonDwellEpisode struct {
	ID            string
	DoorID        string
	DoorName      string
	EnteredAt     time.Time
	ExitedAt      time.Time
	DurationSec   int
	OverThreshold bool
	// Role-rule verdict snapshot (slice 6); LimitSec nil = no role
	// limit recorded, RoleName "" = legacy episode.
	LimitSec  *float64
	OverLimit bool
	RoleName  string
	RuleCode  string
}

// ViolationAttribution is the identity state of one violation: who it is
// attributed to ("" while unknown), by which source, and the matcher's
// confidence for automatic attributions. SnapshotPath is the evidence
// path enroll-from-violation uses as the enrollment photo.
type ViolationAttribution struct {
	ID              string
	SiteID          string
	PersonID        string
	MatchSource     string
	MatchConfidence *float64
	SnapshotPath    string
}

// DwellEpisode is one completed door dwell: an entry/exit pair at a dwell
// door, attributed to the enrolled person when known, otherwise to the
// anonymous appearance cluster that produced it. DurationSec is computed
// by the backend from the two timestamps, never trusted from the worker.
type DwellEpisode struct {
	ID            string
	SiteID        string
	DoorID        string
	PersonID      string
	ClusterRef    string
	EnteredAt     time.Time
	ExitedAt      time.Time
	DurationSec   int
	OverThreshold bool
	// Role-rule verdict (slice 6), worker-supplied at ingestion.
	LimitSec     *float64
	OverLimit    bool
	RoleID       string
	RoleName     string
	RuleCode     string
	RulesVersion string
}

// PersonMonthRow is one person's month: violation totals by type with
// first/last timestamps, and the dwell summary over the same window.
// PersonID and PhotoID identify the registry row behind the business id
// so the UI can open the person's record (and show their photo) straight
// from a report row.
type PersonMonthRow struct {
	PersonID           string
	PhotoID            string
	BusinessID         string
	FullName           string
	RoleName           string // the person's current role
	Total              int
	ByType             map[string]int
	ByRule             map[string]int // role-rule violations by rule_code
	FirstAt            *time.Time
	LastAt             *time.Time
	DwellVisits        int
	DwellTotalSec      int64
	DwellOverThreshold int
	DwellOverLimit     int // over the role dwell limit (slice 6)
	DwellLongestSec    int64
}

// UnknownDwellCluster is one anonymous cluster's dwell month: the person
// is not enrolled (yet), but their stays are still counted, so nothing
// hides behind "unknown".
type UnknownDwellCluster struct {
	ClusterRef    string
	Visits        int
	TotalSec      int64
	OverThreshold int
	LongestSec    int64
}

// UnknownAlertMonth is one month of unknown-person alerts, reported
// separately from violations — alerts accuse nobody and never inflate
// violation totals. Counts are by severity, identity cause and resolution
// outcome.
type UnknownAlertMonth struct {
	Total        int
	BySeverity   map[string]int
	ByCause      map[string]int
	ByResolution map[string]int // enrolled | visit | dismissed | auto_cancelled | pending
}

// MonthlyPersonReport is one site's month: every enrolled person with at
// least one violation or dwell episode in the window (repeat offenders
// first), plus the unattributed remainder — violations with no person and
// dwell clusters with no enrollment. ByRole counts violations by the role
// snapshot taken when each violation was decided (legacy violations
// without a snapshot are absent), ByRule by rule_code, and UnknownAlerts
// is the separate unknown-alert section.
type MonthlyPersonReport struct {
	SiteID        string
	Month         string
	From          time.Time
	To            time.Time
	Persons       []PersonMonthRow
	UnknownTotal  int
	UnknownByType map[string]int
	UnknownDwell  []UnknownDwellCluster
	ByRole        map[string]int
	ByRule        map[string]int
	UnknownAlerts UnknownAlertMonth
}

// PersonRegistryStore keeps the enrolled registry, violation attribution
// and dwell episodes inside each site's tenant scope.
type PersonRegistryStore interface {
	// CreateRegistryPerson enrolls one person. A business id already enrolled in
	// the site returns ErrPersonExists; an unknown site returns
	// ErrNotFound. embeddingEnc is the sealed embedding ("" when the
	// enrollment carries none yet).
	CreateRegistryPerson(ctx context.Context, siteID string, p Person, embeddingEnc string) (Person, error)
	// ListRegistryPersons returns the site's registry, ordered by name.
	ListRegistryPersons(ctx context.Context, siteID string) ([]Person, error)
	// FindRegistryPerson returns one registry entry by its registry id, or
	// ErrNotFound.
	FindRegistryPerson(ctx context.Context, siteID, personID string) (Person, error)
	// FindRegistryPersonByBusinessID returns one entry by the operator's id for
	// the person, or ErrNotFound.
	FindRegistryPersonByBusinessID(ctx context.Context, siteID, businessID string) (Person, error)
	// UpdateRegistryPerson renames a person and/or replaces the sealed embedding.
	// A nil field is left unchanged. A missing person returns ErrNotFound.
	UpdateRegistryPerson(ctx context.Context, siteID, personID string, fullName *string, embeddingEnc *string) (Person, error)
	// SavePersonPhoto stores one sealed photo for the person and makes it
	// the person's current photo, returning the photo id. Re-uploading the
	// identical photo is a no-op that returns the existing photo id.
	SavePersonPhoto(ctx context.Context, siteID, personID string, sealed []byte, mimeType, sha256Hex string, byteSize int, createdBy string) (string, error)
	// OpenPersonPhoto returns the sealed bytes of the person's current
	// photo. A photo id that is not the person's current photo, or a
	// missing person, returns ErrNotFound.
	OpenPersonPhoto(ctx context.Context, siteID, personID, photoID string) (sealed []byte, mimeType string, err error)
	// FindViolationAttribution returns one violation's identity state, or
	// ErrNotFound when the violation is not in the site.
	FindViolationAttribution(ctx context.Context, siteID, violationID string) (ViolationAttribution, error)
	// SetViolationAttribution attributes one violation to a person. The
	// caller decides whether an existing attribution may be replaced;
	// this method writes unconditionally within the site scope.
	SetViolationAttribution(ctx context.Context, siteID, violationID, businessID, source string, confidence *float64) error
	// ClearViolationAttribution removes a violation's attribution,
	// returning it to unknown.
	ClearViolationAttribution(ctx context.Context, siteID, violationID string) error
	// RecordDwellEpisode stores one completed dwell episode. The worker
	// supplies the episode id, so a retried delivery stores nothing twice
	// and is not an error. An unknown site, or a person id that is not
	// enrolled in the site, returns ErrNotFound.
	RecordDwellEpisode(ctx context.Context, siteID string, ep DwellEpisode) error
	// AttributeDwellCluster attributes every unattributed dwell episode
	// of one anonymous cluster to a person and returns how many episodes
	// moved. Enrolling a cluster makes its history follow the person.
	AttributeDwellCluster(ctx context.Context, siteID, clusterRef, businessID string) (int, error)
	// MonthlyPersonReport aggregates the site's violations and dwell
	// episodes over [from, to). Persons are ordered by violation total
	// descending (repeat offenders first), then name.
	MonthlyPersonReport(ctx context.Context, siteID string, from, to time.Time) (MonthlyPersonReport, error)
	// ListRegistryEmbeddings returns the sealed face embedding of every
	// enrolled person in the site who has one, ordered by business id.
	// It exists for the edge registry sync only; operator reads never see
	// embedding material, sealed or otherwise.
	ListRegistryEmbeddings(ctx context.Context, siteID string) ([]RegistryEmbedding, error)
	// DeleteRegistryPerson removes one enrollment and everything that
	// names it: the stored photos go with the row, violation attributions
	// to the person are cleared (the violations themselves stay, back to
	// unknown), and the person's dwell episodes are deleted with them —
	// removal means the system no longer knows this person at all. A
	// missing person (or site) returns ErrNotFound. The removed entry is
	// returned for the audit record.
	DeleteRegistryPerson(ctx context.Context, siteID, personID string) (Person, error)
	// PersonDwell returns one person's dwell totals and their most recent
	// completed episodes (newest first, capped). An unknown business id
	// returns ErrNotFound.
	PersonDwell(ctx context.Context, siteID, businessID string) (PersonDwellSummary, []PersonDwellEpisode, error)
}
