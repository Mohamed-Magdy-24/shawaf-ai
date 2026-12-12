package ports

import (
	"context"
	"errors"
	"time"
)

// Role-based rules (spec ROLE_BASED_RULES, owner directive 2026-12-10):
// roles are operator-defined data per site, never hardcoded evaluation
// logic. Worker (denied by default), Management (not restricted) and
// Visitor are seeded rows the operator can rename and re-rule. There is
// deliberately no Unknown role: an unidentified person is an alert state
// the operator resolves (enroll or mark as visit), never a violation.

const (
	RoleAccessAllowed = "allowed"
	RoleAccessDenied  = "denied"
)

// Rollout modes for role rules. Enforcement ships dark: off is the legacy
// behaviour, shadow previews would-be outcomes, enforce emits.
const (
	RoleModeOff     = "off"
	RoleModeShadow  = "shadow"
	RoleModeEnforce = "enforce"
)

// Rule codes a role-evaluated violation can carry (violations.rule_code).
const (
	RuleZoneAccessDenied  = "zone_access_denied"
	RulePPEMaskMissing    = "ppe_mask_missing"
	RulePPEHairnetMissing = "ppe_hairnet_missing"
	RuleDwellOverLimit    = "dwell_over_limit"
)

// Identity status of a candidate episode. Under role rules an emitted
// violation is identified by construction; the unknown values belong to
// unknown alerts and the legacy post-hoc attribution path.
const (
	IdentityIdentified      = "identified"
	IdentityNotEnrolled     = "not_enrolled"
	IdentityNotIdentifiable = "not_identifiable"
)

// Unknown-alert severities, derived from the zone type by default and
// overridable per zone type in site settings.
const (
	AlertSeverityRoutine  = "routine"
	AlertSeverityElevated = "elevated"
	AlertSeverityCritical = "critical"
)

// Unknown-alert lifecycle. A pending alert is resolved exactly once, by
// the operator (enrolled / visit / dismissed) or by the edge identifying
// the person later in the episode (auto_cancelled).
const (
	AlertPending       = "pending"
	AlertEnrolled      = "enrolled"
	AlertVisit         = "visit"
	AlertDismissed     = "dismissed"
	AlertAutoCancelled = "auto_cancelled"
)

// Visit lifecycle. An active visit recognises its visitor under the
// visitor role until valid_until; the temporary embedding never outlives
// the window.
const (
	VisitActive  = "active"
	VisitEnded   = "ended"
	VisitExpired = "expired"
)

// Zone types a matrix rule or severity override may name (migration 00033
// floor_zones.type space).
var RoleZoneTypes = []string{
	"smoking_allowed", "smoking_forbidden", "restricted_entry",
	"ppe_required", "vehicle_only", "pedestrian_walkway", "loitering_watch",
}

// ValidRoleZoneType reports whether a zone type may be named by a matrix
// cell or a severity override.
func ValidRoleZoneType(zoneType string) bool {
	for _, t := range RoleZoneTypes {
		if t == zoneType {
			return true
		}
	}
	return false
}

// ErrRoleExists reports a role create/rename whose name is already taken
// in the site (case-insensitive).
var ErrRoleExists = errors.New("a role with this name already exists in this site")

// ErrRoleInUse reports a role delete refused because people are assigned,
// active visits reference it, or it is a system role. The counts ride in
// RoleInUseError so the API can say exactly what blocks the delete.
var ErrRoleInUse = errors.New("role is in use")

type RoleInUseError struct {
	System       bool
	Persons      int
	ActiveVisits int
}

func (e *RoleInUseError) Error() string { return ErrRoleInUse.Error() }
func (e *RoleInUseError) Unwrap() error { return ErrRoleInUse }

// ErrAlertResolved reports a resolution attempt on an alert that is no
// longer pending (two operators, one queue). Status carries the current
// status so the API can answer 409 with it.
var ErrAlertResolved = errors.New("unknown alert already resolved")

type AlertResolvedError struct{ Status string }

func (e *AlertResolvedError) Error() string { return ErrAlertResolved.Error() }
func (e *AlertResolvedError) Unwrap() error { return ErrAlertResolved }

// PersonRole is one operator-defined role: defaults plus an optional
// dwell limit. DwellLimitMin nil means inherit (the door threshold is
// the fallback); 0 means explicitly no limit (the Management seed,
// migration 00041); a positive value is the limit in minutes. The
// nil/0 distinction is load-bearing — Worker inherits, Management is
// unlimited, and both were nil before slice 6. AssignedCount is
// filled by list reads.
type PersonRole struct {
	ID                     string
	SiteID                 string
	Name                   string
	Description            string
	IsSystem               bool
	DefaultAccess          string
	DefaultMaskRequired    bool
	DefaultHairnetRequired bool
	DwellLimitMin          *int
	SortOrder              int
	AssignedCount          int
	CreatedAt              time.Time
	UpdatedAt              time.Time
}

// RoleZoneRule is one matrix cell: a role against one specific zone
// (ZoneID set) or one zone type (ZoneType set), never both. Every
// dimension is tri-state — nil inherits from the next resolution level
// (specific zone > zone type > role default). Schedule reuses the zone
// schedule window shape; nil means the cell applies at all times.
type RoleZoneRule struct {
	ID              string
	RoleID          string
	ZoneID          string // "" when this is a zone-type cell
	ZoneType        string // "" when this is a specific-zone cell
	Access          *string
	MaskRequired    *bool
	HairnetRequired *bool
	DwellLimitMin   *int
	Schedule        []ZoneScheduleWindow // nil = always
}

// SiteRoleSettings is the site's rollout state: mode, the role applied
// during visits, and per-zone-type unknown-alert severity overrides
// (nil = the spec defaults).
type SiteRoleSettings struct {
	SiteID             string
	Mode               string
	VisitorRoleID      string // "" when no visitor role is designated
	SeverityByZoneType map[string]string
	UpdatedBy          string
	UpdatedAt          time.Time
}

// SeverityFor resolves the unknown-alert severity for one zone type: the
// operator override when set, the spec seed otherwise.
func (s SiteRoleSettings) SeverityFor(zoneType string) string {
	if s.SeverityByZoneType != nil {
		if sev, ok := s.SeverityByZoneType[zoneType]; ok && sev != "" {
			return sev
		}
	}
	return DefaultAlertSeverity(zoneType)
}

// DefaultAlertSeverity is the spec severity seed for one zone type:
// restricted_entry is critical, ppe_required (production) is elevated,
// everything else routine.
func DefaultAlertSeverity(zoneType string) string {
	switch zoneType {
	case "restricted_entry":
		return AlertSeverityCritical
	case "ppe_required":
		return AlertSeverityElevated
	default:
		return AlertSeverityRoutine
	}
}

// UnknownAlert is one unidentified-person episode awaiting the operator's
// decision. PPEObservations is context for the operator, never a
// violation. EmbeddingEnc is the sealed temporary embedding the worker
// computed when the face was usable ("" otherwise); it is never served to
// operators and is cleared on resolution.
type UnknownAlert struct {
	ID               string
	SiteID           string
	EpisodeKey       string
	ZoneID           string
	ZoneName         string
	ZoneType         string
	CameraID         string
	CameraName       string
	Severity         string
	IdentityStatus   string
	PPEObservations  map[string]interface{}
	SnapshotPath     string
	ClipPath         string
	HasEmbedding     bool
	EmbeddingEnc     string // store-internal; handlers never serialise it
	FirstSeenAt      time.Time
	LastSeenAt       time.Time
	SightingCount    int
	Status           string
	ResolvedPersonID string
	ResolvedVisitID  string
	DismissReason    string
	ResolvedBy       string
	ResolvedAt       *time.Time
	RulesVersion     string
	CreatedAt        time.Time
	UpdatedAt        time.Time
}

// UnknownAlertFilter narrows the queue list. Empty fields mean no filter.
type UnknownAlertFilter struct {
	Status         string
	Severity       string
	IdentityStatus string
	Limit          int
}

// Visit is one marked factory visit. During [ValidFrom, ValidUntil] the
// visitor is recognised by the temporary sealed embedding and evaluated
// under the visitor role; AllowedZoneIDs empty means the visitor matrix
// decides. The embedding is deleted when the visit ends or expires.
type Visit struct {
	ID             string
	SiteID         string
	VisitorName    string
	HostPersonID   string
	HostName       string
	Purpose        string
	ValidFrom      time.Time
	ValidUntil     time.Time
	AllowedZoneIDs []string
	Status         string
	HasEmbedding   bool
	EmbeddingEnc   string // store-internal; handlers never serialise it
	OriginAlertID  string
	CreatedBy      string
	CreatedAt      time.Time
	UpdatedAt      time.Time
}

// ShadowCounter is one aggregate shadow-mode count. Shadow stores counts
// only — never snapshots or person references.
type ShadowCounter struct {
	Outcome        string // would_violate | suppressed | unknown_alert
	RuleCode       string
	RoleName       string
	IdentityStatus string
	Severity       string
	Count          int64
}

// ShadowSummary is the site's shadow preview over a window: would-be
// violations by rule, suppressions, and unknown alerts by severity.
type ShadowSummary struct {
	SiteID         string
	From           time.Time
	To             time.Time
	WouldViolate   map[string]int64 // by rule_code
	Suppressed     int64
	UnknownBySev   map[string]int64
	ByRole         map[string]int64 // would-violate by role name
	TotalWouldViol int64
	TotalUnknown   int64
}

// RoleRelayData is everything the edge person-registry document needs
// beyond enrolled embeddings: roles, matrix, settings and active visits,
// read in one tenant scope so identity and rules apply atomically.
type RoleRelayData struct {
	Roles    []PersonRole
	Rules    []RoleZoneRule
	Settings SiteRoleSettings
	Visits   []Visit // active, unexpired, with embedding only
}

// PersonRoleStore keeps roles, the rule matrix, unknown alerts and visits
// inside each site's tenant scope.
type PersonRoleStore interface {
	// ListPersonRoles returns the site's roles in sort order with assigned
	// counts, seeding Worker/Management/Visitor and the settings row when
	// the site has none yet. An unknown site returns ErrNotFound.
	ListPersonRoles(ctx context.Context, siteID string) ([]PersonRole, error)
	// CreatePersonRole adds a custom role. A taken name returns
	// ErrRoleExists; an unknown site returns ErrNotFound.
	CreatePersonRole(ctx context.Context, siteID string, role PersonRole) (PersonRole, error)
	// UpdatePersonRole renames/re-rules one role. A nil field is left
	// unchanged. System roles may be renamed and re-ruled, never deleted.
	UpdatePersonRole(ctx context.Context, siteID, roleID string, patch PersonRolePatch) (PersonRole, error)
	// DeletePersonRole removes a custom role and its matrix rules in one
	// transaction. System roles, roles with people assigned, and the
	// visitor role while active visits reference it return
	// *RoleInUseError. The removed role is returned for the audit record.
	DeletePersonRole(ctx context.Context, siteID, roleID string) (PersonRole, error)
	// RoleRules returns the role's whole matrix.
	RoleRules(ctx context.Context, siteID, roleID string) ([]RoleZoneRule, error)
	// ReplaceRoleRules atomically replaces the role's whole matrix. A cell
	// naming a zone that does not exist in the site returns ErrNotFound —
	// dangling rules never reach the worker.
	ReplaceRoleRules(ctx context.Context, siteID, roleID string, rules []RoleZoneRule) ([]RoleZoneRule, error)
	// RoleSettings reads the site's rollout settings, seeding defaults
	// when absent.
	RoleSettings(ctx context.Context, siteID string) (SiteRoleSettings, error)
	// UpdateRoleSettings sets mode / visitor role / severity overrides.
	// A visitor role outside the site returns ErrNotFound.
	UpdateRoleSettings(ctx context.Context, siteID string, settings SiteRoleSettings, updatedBy string) (SiteRoleSettings, error)
	// AssignPersonRole moves one enrolled person to a role in the same
	// site, returning the previous role id for the audit record.
	AssignPersonRole(ctx context.Context, siteID, personID, roleID string) (previousRoleID string, err error)
	// UpsertUnknownAlert ingests one unknown episode from the edge,
	// idempotent by (site, episode_key): a re-sighting updates last-seen,
	// count and evidence in place and never duplicates the queue item. A
	// resolved alert is never reopened by a late re-sighting. Returns the
	// stored alert and whether it was newly created.
	UpsertUnknownAlert(ctx context.Context, siteID string, alert UnknownAlert) (stored UnknownAlert, created bool, err error)
	// ListUnknownAlerts returns the queue, pending first and critical
	// first within pending, then newest.
	ListUnknownAlerts(ctx context.Context, siteID string, filter UnknownAlertFilter) ([]UnknownAlert, error)
	// FindUnknownAlert returns one alert, or ErrNotFound.
	FindUnknownAlert(ctx context.Context, siteID, alertID string) (UnknownAlert, error)
	// ResolveUnknownAlertEnroll enrolls the alerted person and links the
	// alert in one transaction. A business id already enrolled returns
	// ErrPersonExists; an alert no longer pending returns
	// *AlertResolvedError. No violation is ever created for the sighting.
	ResolveUnknownAlertEnroll(ctx context.Context, siteID, alertID string, person Person, embeddingEnc, resolvedBy string) (Person, UnknownAlert, error)
	// ResolveUnknownAlertVisit creates a visit from a pending alert,
	// carrying the alert's sealed embedding into the visit, and links the
	// alert in one transaction.
	ResolveUnknownAlertVisit(ctx context.Context, siteID, alertID string, visit Visit, resolvedBy string) (Visit, UnknownAlert, error)
	// DismissUnknownAlert closes a pending alert with the operator's
	// reason, clearing any sealed embedding.
	DismissUnknownAlert(ctx context.Context, siteID, alertID, reason, resolvedBy string) (UnknownAlert, error)
	// AutoCancelUnknownAlert closes a pending alert the edge later
	// identified within the episode. Already-resolved alerts are left
	// untouched and reported as not cancelled.
	AutoCancelUnknownAlert(ctx context.Context, siteID, episodeKey string) (cancelled bool, err error)
	// ListVisits returns the site's visits, active first then newest.
	ListVisits(ctx context.Context, siteID string) ([]Visit, error)
	// CreateVisit pre-creates an expected visit. embeddingEnc is the
	// sealed temporary embedding ("" when no usable photo was supplied).
	CreateVisit(ctx context.Context, siteID string, visit Visit, embeddingEnc string) (Visit, error)
	// EndVisit ends an active visit early and deletes its embedding.
	// Ending an already-ended/expired visit is a no-op returning it.
	EndVisit(ctx context.Context, siteID, visitID string) (Visit, error)
	// ExpireVisits expires every active visit in the site whose window has
	// passed, deleting embeddings, and returns the expired visits for
	// audit. Called by the sweeper per site.
	ExpireVisits(ctx context.Context, siteID string, now time.Time) ([]Visit, error)
	// RecordShadowCounters adds aggregate shadow counts for the hour
	// bucket containing at. Counts only; nothing identifying is stored.
	RecordShadowCounters(ctx context.Context, siteID string, at time.Time, counters []ShadowCounter) error
	// ShadowSummary aggregates shadow counters over [from, to).
	ShadowSummary(ctx context.Context, siteID string, from, to time.Time) (ShadowSummary, error)
	// RoleRelayData reads roles, matrix, settings and active visits for
	// the edge document in one tenant scope.
	RoleRelayData(ctx context.Context, siteID string, now time.Time) (RoleRelayData, error)
}

// PersonRolePatch is a partial role update; nil fields are unchanged.
type PersonRolePatch struct {
	Name                   *string
	Description            *string
	DefaultAccess          *string
	DefaultMaskRequired    *bool
	DefaultHairnetRequired *bool
	DwellLimitMin          **int // outer nil = unchanged; inner nil = clear the limit
	SortOrder              *int
}
