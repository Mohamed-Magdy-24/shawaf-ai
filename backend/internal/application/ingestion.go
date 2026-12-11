package application

import (
	"context"
	"errors"
	"fmt"
	"math"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/domain/zonerule"
)

// SubmitEventRequest encapsulates incoming detection events from edge AI workers
type SubmitEventRequest struct {
	EventID         string          `json:"event_id,omitempty"`
	SiteID          string          `json:"site_id"`
	CameraID        string          `json:"camera_id"`
	ZoneID          string          `json:"zone_id,omitempty"`
	EventType       string          `json:"event_type"`
	Severity        domain.Severity `json:"severity"`
	OccurredAt      time.Time       `json:"occurred_at"`
	ModelID         string          `json:"model_id,omitempty"`
	ModelVersion    string          `json:"model_version,omitempty"`
	RuleID          string          `json:"rule_id,omitempty"`
	RuleVersion     string          `json:"rule_version,omitempty"`
	Confidence      float32         `json:"confidence"`
	SnapshotRelPath string          `json:"snapshot_rel_path,omitempty"`
	SubjectStatus   string          `json:"subject_status,omitempty"`
	EmployeeID      string          `json:"employee_id,omitempty"`
	EmployeeName    string          `json:"employee_name,omitempty"`
	// Role-rule snapshot: optional; absent on legacy events.
	PersonBusinessID      string      `json:"person_business_id,omitempty"`
	PersonMatchConfidence float64     `json:"person_match_confidence,omitempty"`
	RoleID                string      `json:"role_id,omitempty"`
	RoleName              string      `json:"role_name,omitempty"`
	RuleCode              string      `json:"rule_code,omitempty"`
	IdentityStatus        string      `json:"identity_status,omitempty"`
	VisitID               string      `json:"visit_id,omitempty"`
	RulesVersion          string      `json:"rules_version,omitempty"`
	BBox                  []float64   `json:"bbox,omitempty"`
	Payload               interface{} `json:"payload,omitempty"`
}

// ErrInvalidEvent marks an event the worker must not retry: it can never be stored as sent.
var ErrInvalidEvent = errors.New("invalid event")

const (
	maxEventClockSkew = 5 * time.Minute
	maxBBoxValues     = 16
)

var eventIDPattern = regexp.MustCompile(`^[A-Za-z0-9._:-]+$`)

func hasControlChars(s string) bool {
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return true
		}
	}
	return false
}

func validateEvent(req *SubmitEventRequest) error {
	switch req.Severity {
	case domain.SeverityInfo, domain.SeverityWarning, domain.SeverityCritical, domain.SeverityCriticalFire:
	default:
		return fmt.Errorf("%w: unknown severity", ErrInvalidEvent)
	}
	if req.EventType == "" || len(req.EventType) > 100 || len(req.SiteID) > 64 || len(req.CameraID) > 100 ||
		len(req.ZoneID) > 100 || len(req.SnapshotRelPath) > 255 || len(req.EmployeeID) > 100 || len(req.EmployeeName) > 200 {
		return fmt.Errorf("%w: missing or oversized field", ErrInvalidEvent)
	}
	if len(req.EventID) > 64 || (req.EventID != "" && !eventIDPattern.MatchString(req.EventID)) {
		return fmt.Errorf("%w: event_id must be up to 64 letters, digits or . _ : -", ErrInvalidEvent)
	}
	for _, f := range []string{req.EventType, req.SiteID, req.CameraID, req.ZoneID, req.ModelID, req.ModelVersion, req.RuleID,
		req.RuleVersion, req.SnapshotRelPath, req.SubjectStatus, req.EmployeeID, req.EmployeeName,
		req.PersonBusinessID, req.RoleID, req.RoleName, req.RuleCode, req.IdentityStatus, req.VisitID, req.RulesVersion} {
		if hasControlChars(f) {
			return fmt.Errorf("%w: control characters are not allowed", ErrInvalidEvent)
		}
	}
	if p := req.SnapshotRelPath; p != "" && (strings.HasPrefix(p, "/") || strings.Contains(p, "..") || strings.Contains(p, "\\")) {
		return fmt.Errorf("%w: snapshot path must be relative and stay inside the evidence folder", ErrInvalidEvent)
	}
	if len(req.BBox) > maxBBoxValues {
		return fmt.Errorf("%w: bbox has too many values", ErrInvalidEvent)
	}
	if c := float64(req.Confidence); math.IsNaN(c) || c < 0 || c > 1 {
		return fmt.Errorf("%w: confidence must be between 0 and 1", ErrInvalidEvent)
	}
	if !req.OccurredAt.IsZero() && req.OccurredAt.After(time.Now().Add(maxEventClockSkew)) {
		return fmt.Errorf("%w: occurred_at is in the future", ErrInvalidEvent)
	}
	// Role-rule snapshot fields, when present, must be well-formed; the
	// database CHECKs are the backstop, not the contract.
	if len(req.PersonBusinessID) > 100 || len(req.RoleID) > 64 || len(req.RoleName) > 100 ||
		len(req.VisitID) > 64 || len(req.RulesVersion) > 128 {
		return fmt.Errorf("%w: oversized role-rule field", ErrInvalidEvent)
	}
	switch req.RuleCode {
	case "", "zone_access_denied", "ppe_mask_missing", "ppe_hairnet_missing", "dwell_over_limit":
	default:
		return fmt.Errorf("%w: unknown rule_code", ErrInvalidEvent)
	}
	switch req.IdentityStatus {
	case "", "identified", "not_enrolled", "not_identifiable":
	default:
		return fmt.Errorf("%w: unknown identity_status", ErrInvalidEvent)
	}
	if c := req.PersonMatchConfidence; math.IsNaN(c) || c < 0 || c > 1 {
		return fmt.Errorf("%w: person_match_confidence must be between 0 and 1", ErrInvalidEvent)
	}
	return nil
}

// IngestionService coordinates secure event processing and outbox emission
type IngestionService struct {
	repo  domain.EventRepository
	rules ZoneRuleSource
}

// ZoneRuleSource finds the rule of the zone an event came from. Optional: without it every event is stored as before.
type ZoneRuleSource interface {
	ZoneRuleByID(ctx context.Context, siteID, zoneID string) (zonerule.Rule, bool, error)
}

// DepartmentSource looks up the department of an employee a face may be matched to. found is false when
// there is no such active employee or face matching is off, so the match cannot count as a lead.
type DepartmentSource interface {
	EmployeeDepartment(ctx context.Context, siteID, employeeID string) (department string, found bool, err error)
}

// WithZoneRules makes ingestion apply the operator's zone rules.
func (s *IngestionService) WithZoneRules(r ZoneRuleSource) *IngestionService {
	s.rules = r
	return s
}

// NewIngestionService initializes the ingestion service
func NewIngestionService(repo domain.EventRepository) *IngestionService {
	return &IngestionService{
		repo: repo,
	}
}

// SubmitEvent processes an edge event within an RLS-isolated transaction
func (s *IngestionService) SubmitEvent(ctx context.Context, req *SubmitEventRequest) (*domain.Event, error) {
	if req.SiteID == "" || req.CameraID == "" {
		return nil, fmt.Errorf("%w: site_id and camera_id are mandatory", ErrInvalidEvent)
	}
	if err := validateEvent(req); err != nil {
		return nil, err
	}
	if req.OccurredAt.IsZero() {
		req.OccurredAt = time.Now().UTC()
	}

	eventID := req.EventID
	if eventID == "" {
		eventID = uuid.New().String()
	}

	// Model identity comes only from the worker that ran the model. If it sends
	// none we store none, rather than labelling events with a model that may not have run.
	modelID := req.ModelID
	modelVersion := req.ModelVersion
	ruleID := req.RuleID
	if ruleID == "" {
		ruleID = "spatial_polygon_v1"
	}
	ruleVersion := req.RuleVersion
	if ruleVersion == "" {
		ruleVersion = "v1.0"
	}
	subjectStatus := req.SubjectStatus
	if subjectStatus == "" {
		subjectStatus = "UNKNOWN"
	}

	zoneName, ruleText := "", ""
	if s.rules != nil && req.ZoneID != "" {
		rule, found, err := s.rules.ZoneRuleByID(ctx, req.SiteID, req.ZoneID)
		if err != nil {
			return nil, err
		}
		if found {
			person := zonerule.Person{Verified: subjectStatus == "IDENTIFIED" && req.EmployeeID != ""}
			if ds, ok := s.rules.(DepartmentSource); ok && req.EmployeeID != "" && rule.Mode == zonerule.AuthorizedOnly {
				dept, found, derr := ds.EmployeeDepartment(ctx, req.SiteID, req.EmployeeID)
				if derr != nil {
					return nil, derr
				}
				person.Department, person.Lead = dept, found && !person.Verified
			}
			outcome := rule.Assess(person, req.OccurredAt)
			if outcome == zonerule.Allowed {
				return nil, domain.ErrEventSuppressed
			}
			zoneName, ruleText = rule.Name, rule.Describe()
			if outcome == zonerule.NeedsReview {
				ruleText = rule.DescribeReview()
			}
		}
	}

	event := &domain.Event{
		ZoneName:              zoneName,
		RuleText:              ruleText,
		EventID:               eventID,
		SiteID:                req.SiteID,
		CameraID:              req.CameraID,
		ZoneID:                req.ZoneID,
		EventType:             req.EventType,
		Severity:              req.Severity,
		OccurredAt:            req.OccurredAt,
		ReceivedAt:            time.Now().UTC(),
		ModelID:               modelID,
		ModelVersion:          modelVersion,
		RuleID:                ruleID,
		RuleVersion:           ruleVersion,
		Confidence:            req.Confidence,
		SnapshotRelPath:       req.SnapshotRelPath,
		SubjectStatus:         subjectStatus,
		EmployeeID:            req.EmployeeID,
		PersonBusinessID:      req.PersonBusinessID,
		PersonMatchConfidence: req.PersonMatchConfidence,
		RoleID:                req.RoleID,
		RoleName:              req.RoleName,
		RuleCode:              req.RuleCode,
		IdentityStatus:        req.IdentityStatus,
		VisitID:               req.VisitID,
		RulesVersion:          req.RulesVersion,
		EmployeeName:          req.EmployeeName,
		State:                 domain.StateNew,
		CreatedAt:             time.Now().UTC(),
	}

	if err := s.repo.InsertEvent(ctx, event); err != nil {
		if errors.Is(err, domain.ErrInvalidCameraID) {
			return nil, fmt.Errorf("%w: camera is not registered for this site", ErrInvalidEvent)
		}
		return nil, err
	}

	return event, nil
}

// RecordHeartbeat updates camera health and active stream status under tenant RLS
func (s *IngestionService) RecordHeartbeat(ctx context.Context, siteID, cameraID string, fps float64, drops int64, latencyMs float64) error {
	if siteID == "" || cameraID == "" {
		return errors.New("site_id and camera_id required")
	}

	var d uint64
	if drops > 0 {
		d = uint64(drops)
	}

	return s.repo.UpdateCameraHealth(ctx, siteID, cameraID, true, fps, d)
}
