package httpapi

import (
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Role-based rules operator surface (migration 00040, spec
// ROLE_BASED_RULES). Roles and their zone matrix are site data the
// operator defines: Worker is restricted to assigned places, Management
// is not, and every dimension is configurable per role, per zone type
// and per specific zone. Matrix and mode writes are admin-only — they
// decide who is accused of what; assignment and alert resolution are
// operator work.

const (
	maxRoleNameLen        = 100 // person_roles.name VARCHAR(100)
	maxRoleDescriptionLen = 500
	maxDwellLimitMin      = 24 * 60
	maxMatrixRules        = 512
)

func roleJSON(r ports.PersonRole) map[string]interface{} {
	var dwell interface{}
	if r.DwellLimitMin != nil {
		dwell = *r.DwellLimitMin
	}
	return map[string]interface{}{
		"id":                       r.ID,
		"site_id":                  r.SiteID,
		"name":                     r.Name,
		"description":              r.Description,
		"is_system":                r.IsSystem,
		"default_access":           r.DefaultAccess,
		"default_mask_required":    r.DefaultMaskRequired,
		"default_hairnet_required": r.DefaultHairnetRequired,
		"dwell_limit_min":          dwell,
		"sort_order":               r.SortOrder,
		"assigned_count":           r.AssignedCount,
		"created_at":               r.CreatedAt.UTC().Format(time.RFC3339),
		"updated_at":               r.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

func roleRuleJSON(r ports.RoleZoneRule) map[string]interface{} {
	var zoneID, zoneType, access, mask, hairnet, dwell, schedule interface{}
	if r.ZoneID != "" {
		zoneID = r.ZoneID
	}
	if r.ZoneType != "" {
		zoneType = r.ZoneType
	}
	if r.Access != nil {
		access = *r.Access
	}
	if r.MaskRequired != nil {
		mask = *r.MaskRequired
	}
	if r.HairnetRequired != nil {
		hairnet = *r.HairnetRequired
	}
	if r.DwellLimitMin != nil {
		dwell = *r.DwellLimitMin
	}
	if r.Schedule != nil {
		windows := make([]map[string]interface{}, 0, len(r.Schedule))
		for _, w := range r.Schedule {
			var days interface{}
			if w.Days != nil {
				days = w.Days
			}
			windows = append(windows, map[string]interface{}{
				"days": days, "start_min": w.StartMin, "end_min": w.EndMin})
		}
		schedule = map[string]interface{}{"windows": windows}
	}
	return map[string]interface{}{
		"id": r.ID, "role_id": r.RoleID, "zone_id": zoneID, "zone_type": zoneType,
		"access": access, "mask_required": mask, "hairnet_required": hairnet,
		"dwell_limit_min": dwell, "schedule": schedule,
	}
}

func roleSettingsJSON(s ports.SiteRoleSettings) map[string]interface{} {
	var visitor interface{}
	if s.VisitorRoleID != "" {
		visitor = s.VisitorRoleID
	}
	severity := map[string]interface{}{}
	for _, zoneType := range ports.RoleZoneTypes {
		severity[zoneType] = s.SeverityFor(zoneType)
	}
	return map[string]interface{}{
		"site_id":               s.SiteID,
		"mode":                  s.Mode,
		"visitor_role_id":       visitor,
		"severity_by_zone_type": severity,
		"updated_by":            s.UpdatedBy,
		"updated_at":            s.UpdatedAt.UTC().Format(time.RFC3339),
	}
}

// rolesGuard is the shared door for the roles surfaces: authenticated
// operator and a wired store.
func (s *Server) rolesGuard(w http.ResponseWriter, r *http.Request) (*UserClaims, bool) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return nil, false
	}
	if s.personRoles == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return nil, false
	}
	return claims, true
}

func (s *Server) requireRoleAdmin(w http.ResponseWriter, claims *UserClaims) bool {
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "ADMIN_ONLY", "Only an administrator can do this.", nil)
		return false
	}
	return true
}

// handleSitePersonRoles routes /api/v1/sites/{site}/person-roles...
func (s *Server) handleSitePersonRoles(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims, ok := s.rolesGuard(w, r)
	if !ok {
		return
	}
	rest := parts[5:]
	switch {
	case len(rest) == 0:
		switch r.Method {
		case http.MethodGet:
			s.handleListPersonRoles(w, r, siteID)
		case http.MethodPost:
			s.handleCreatePersonRole(w, r, siteID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or POST required", nil)
		}
	case len(rest) == 1:
		roleID := rest[0]
		if _, err := uuid.Parse(roleID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The role id is not valid.", nil)
			return
		}
		switch r.Method {
		case http.MethodPatch:
			s.handleUpdatePersonRole(w, r, siteID, roleID, claims)
		case http.MethodDelete:
			s.handleDeletePersonRole(w, r, siteID, roleID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "PATCH or DELETE required", nil)
		}
	case len(rest) == 2 && rest[1] == "rules":
		roleID := rest[0]
		if _, err := uuid.Parse(roleID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The role id is not valid.", nil)
			return
		}
		switch r.Method {
		case http.MethodGet:
			s.handleGetRoleRules(w, r, siteID, roleID)
		case http.MethodPut:
			s.handleReplaceRoleRules(w, r, siteID, roleID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or PUT required", nil)
		}
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown person roles resource", nil)
	}
}

func (s *Server) handleListPersonRoles(w http.ResponseWriter, r *http.Request, siteID string) {
	roles, err := s.personRoles.ListPersonRoles(r.Context(), siteID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the roles.", err)
		return
	}
	out := make([]interface{}, 0, len(roles))
	for _, role := range roles {
		out = append(out, roleJSON(role))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"roles": out})
}

type roleBody struct {
	Name                   *string `json:"name"`
	Description            *string `json:"description"`
	DefaultAccess          *string `json:"default_access"`
	DefaultMaskRequired    *bool   `json:"default_mask_required"`
	DefaultHairnetRequired *bool   `json:"default_hairnet_required"`
	// DwellLimitMin is tri-state: absent leaves it, null clears it, a
	// number sets it. The outer pointer tells absent from present.
	DwellLimitMin **int `json:"dwell_limit_min"`
	SortOrder     *int  `json:"sort_order"`
}

// validate checks the fields that are present; requireName is set on
// creation. It returns a public message, "" when valid.
func (b *roleBody) validate(requireName bool) string {
	if requireName && b.Name == nil {
		return "A role name is required."
	}
	if b.Name != nil && !validPersonField(strings.TrimSpace(*b.Name), maxRoleNameLen) {
		return "A role name of at most 100 characters is required."
	}
	if b.Description != nil && (len([]rune(*b.Description)) > maxRoleDescriptionLen || hasControlChars(*b.Description)) {
		return "The description is too long."
	}
	if b.DefaultAccess != nil && *b.DefaultAccess != ports.RoleAccessAllowed && *b.DefaultAccess != ports.RoleAccessDenied {
		return "default_access must be allowed or denied."
	}
	if b.DwellLimitMin != nil && *b.DwellLimitMin != nil &&
		(**b.DwellLimitMin < 0 || **b.DwellLimitMin > maxDwellLimitMin) {
		return "dwell_limit_min must be between 0 and 1440 (0 = no limit), or null to inherit the door threshold."
	}
	if b.SortOrder != nil && (*b.SortOrder < 0 || *b.SortOrder > 10000) {
		return "sort_order is out of range."
	}
	return ""
}

func (s *Server) handleCreatePersonRole(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims) {
	if !s.requireRoleAdmin(w, claims) {
		return
	}
	var body roleBody
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	if msg := body.validate(true); msg != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_ROLE", msg, nil)
		return
	}
	role := ports.PersonRole{
		Name: strings.TrimSpace(*body.Name), DefaultAccess: ports.RoleAccessDenied,
		DefaultMaskRequired: true, DefaultHairnetRequired: true, SortOrder: 100,
	}
	if body.Description != nil {
		role.Description = strings.TrimSpace(*body.Description)
	}
	if body.DefaultAccess != nil {
		role.DefaultAccess = *body.DefaultAccess
	}
	if body.DefaultMaskRequired != nil {
		role.DefaultMaskRequired = *body.DefaultMaskRequired
	}
	if body.DefaultHairnetRequired != nil {
		role.DefaultHairnetRequired = *body.DefaultHairnetRequired
	}
	if body.DwellLimitMin != nil {
		role.DwellLimitMin = *body.DwellLimitMin
	}
	if body.SortOrder != nil {
		role.SortOrder = *body.SortOrder
	}
	created, err := s.personRoles.CreatePersonRole(r.Context(), siteID, role)
	if errors.Is(err, ports.ErrRoleExists) {
		s.writeError(w, http.StatusConflict, "ROLE_EXISTS", "A role with this name already exists in this site.", nil)
		return
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not create the role.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ROLE_CREATED", "person_role", map[string]interface{}{
		"role_id": created.ID, "name": created.Name, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusCreated, roleJSON(created))
}

func (s *Server) handleUpdatePersonRole(w http.ResponseWriter, r *http.Request, siteID, roleID string, claims *UserClaims) {
	if !s.requireRoleAdmin(w, claims) {
		return
	}
	var body roleBody
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	if body.Name == nil && body.Description == nil && body.DefaultAccess == nil &&
		body.DefaultMaskRequired == nil && body.DefaultHairnetRequired == nil &&
		body.DwellLimitMin == nil && body.SortOrder == nil {
		s.writeError(w, http.StatusBadRequest, "EMPTY_UPDATE", "Nothing to update.", nil)
		return
	}
	if msg := body.validate(false); msg != "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_ROLE", msg, nil)
		return
	}
	patch := ports.PersonRolePatch{
		Description: body.Description, DefaultAccess: body.DefaultAccess,
		DefaultMaskRequired:    body.DefaultMaskRequired,
		DefaultHairnetRequired: body.DefaultHairnetRequired,
		DwellLimitMin:          body.DwellLimitMin, SortOrder: body.SortOrder,
	}
	if body.Name != nil {
		name := strings.TrimSpace(*body.Name)
		patch.Name = &name
	}
	updated, err := s.personRoles.UpdatePersonRole(r.Context(), siteID, roleID, patch)
	if errors.Is(err, ports.ErrRoleExists) {
		s.writeError(w, http.StatusConflict, "ROLE_EXISTS", "A role with this name already exists in this site.", nil)
		return
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "role not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not update the role.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ROLE_UPDATED", "person_role", map[string]interface{}{
		"role_id": updated.ID, "name": updated.Name, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, roleJSON(updated))
}

func (s *Server) handleDeletePersonRole(w http.ResponseWriter, r *http.Request, siteID, roleID string, claims *UserClaims) {
	if !s.requireRoleAdmin(w, claims) {
		return
	}
	deleted, err := s.personRoles.DeletePersonRole(r.Context(), siteID, roleID)
	var inUse *ports.RoleInUseError
	if errors.As(err, &inUse) {
		s.writeError(w, http.StatusConflict, "ROLE_IN_USE",
			"This role cannot be deleted while it is a system role, has people assigned, or has active visits.",
			map[string]interface{}{
				"is_system": inUse.System, "assigned_count": inUse.Persons,
				"active_visits": inUse.ActiveVisits,
			})
		return
	}
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "role not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not delete the role.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ROLE_DELETED", "person_role", map[string]interface{}{
		"role_id": deleted.ID, "name": deleted.Name, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

func (s *Server) handleGetRoleRules(w http.ResponseWriter, r *http.Request, siteID, roleID string) {
	rules, err := s.personRoles.RoleRules(r.Context(), siteID, roleID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "role not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the role rules.", err)
		return
	}
	out := make([]interface{}, 0, len(rules))
	for _, rule := range rules {
		out = append(out, roleRuleJSON(rule))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"role_id": roleID, "rules": out})
}

type roleRuleBody struct {
	ZoneID          *string           `json:"zone_id"`
	ZoneType        *string           `json:"zone_type"`
	Access          *string           `json:"access"`
	MaskRequired    *bool             `json:"mask_required"`
	HairnetRequired *bool             `json:"hairnet_required"`
	DwellLimitMin   *int              `json:"dwell_limit_min"`
	Schedule        *zoneScheduleJSON `json:"schedule"`
}

// toRule validates one matrix cell. A cell with every dimension null is
// meaningless — inherit is expressed by omitting the cell — and a
// duplicate target would make resolution ambiguous; both are refused.
func (b *roleRuleBody) toRule() (ports.RoleZoneRule, string) {
	rule := ports.RoleZoneRule{
		Access: b.Access, MaskRequired: b.MaskRequired,
		HairnetRequired: b.HairnetRequired, DwellLimitMin: b.DwellLimitMin,
	}
	if b.ZoneID != nil {
		rule.ZoneID = strings.TrimSpace(*b.ZoneID)
	}
	if b.ZoneType != nil {
		rule.ZoneType = strings.TrimSpace(*b.ZoneType)
	}
	if (rule.ZoneID == "") == (rule.ZoneType == "") {
		return rule, "Each rule needs exactly one of zone_id or zone_type."
	}
	if rule.ZoneType != "" && !ports.ValidRoleZoneType(rule.ZoneType) {
		return rule, "Unknown zone_type."
	}
	if rule.ZoneID != "" && (len(rule.ZoneID) > 100 || hasControlChars(rule.ZoneID)) {
		return rule, "The zone_id is not valid."
	}
	if rule.Access != nil && *rule.Access != ports.RoleAccessAllowed && *rule.Access != ports.RoleAccessDenied {
		return rule, "access must be allowed or denied."
	}
	if rule.DwellLimitMin != nil && (*rule.DwellLimitMin < 0 || *rule.DwellLimitMin > maxDwellLimitMin) {
		return rule, "dwell_limit_min must be between 0 and 1440 (0 = no limit)."
	}
	if b.Schedule != nil {
		if len(b.Schedule.Windows) > maxScheduleWin {
			return rule, "Too many schedule windows."
		}
		rule.Schedule = []ports.ZoneScheduleWindow{}
		for _, w := range b.Schedule.Windows {
			win, msg := validScheduleWindow(w)
			if msg != "" {
				return rule, msg
			}
			rule.Schedule = append(rule.Schedule, win)
		}
	}
	if rule.Access == nil && rule.MaskRequired == nil && rule.HairnetRequired == nil &&
		rule.DwellLimitMin == nil && rule.Schedule == nil {
		return rule, "A rule with no settings is meaningless; omit it to inherit."
	}
	return rule, ""
}

func (s *Server) handleReplaceRoleRules(w http.ResponseWriter, r *http.Request, siteID, roleID string, claims *UserClaims) {
	if !s.requireRoleAdmin(w, claims) {
		return
	}
	var body struct {
		Rules []roleRuleBody `json:"rules"`
	}
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	if len(body.Rules) > maxMatrixRules {
		s.writeError(w, http.StatusBadRequest, "INVALID_RULES", "Too many rules in one matrix.", nil)
		return
	}
	rules := make([]ports.RoleZoneRule, 0, len(body.Rules))
	seen := map[string]bool{}
	for i := range body.Rules {
		rule, msg := body.Rules[i].toRule()
		if msg != "" {
			s.writeError(w, http.StatusBadRequest, "INVALID_RULES", msg, nil)
			return
		}
		key := rule.ZoneID + "\x00" + rule.ZoneType
		if seen[key] {
			s.writeError(w, http.StatusBadRequest, "INVALID_RULES", "Duplicate rule for the same zone or zone type.", nil)
			return
		}
		seen[key] = true
		rules = append(rules, rule)
	}
	stored, err := s.personRoles.ReplaceRoleRules(r.Context(), siteID, roleID, rules)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "role or zone not found in this site", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not save the role rules.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ROLE_RULES_UPDATED", "person_role", map[string]interface{}{
		"role_id": roleID, "rule_count": len(stored), "operator": claims.FullName,
	})
	out := make([]interface{}, 0, len(stored))
	for _, rule := range stored {
		out = append(out, roleRuleJSON(rule))
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"role_id": roleID, "rules": out})
}

// handleSiteRoleRules routes /api/v1/sites/{site}/role-rules...
func (s *Server) handleSiteRoleRules(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	claims, ok := s.rolesGuard(w, r)
	if !ok {
		return
	}
	rest := parts[5:]
	switch {
	case len(rest) == 1 && rest[0] == "settings":
		switch r.Method {
		case http.MethodGet:
			settings, err := s.personRoles.RoleSettings(r.Context(), siteID)
			if errors.Is(err, ports.ErrNotFound) {
				s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site not found", nil)
				return
			}
			if err != nil {
				s.fail(w, http.StatusInternalServerError, "Could not read the role settings.", err)
				return
			}
			s.writeJSON(w, http.StatusOK, roleSettingsJSON(settings))
		case http.MethodPut:
			s.handleUpdateRoleSettings(w, r, siteID, claims)
		default:
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET or PUT required", nil)
		}
	case len(rest) == 1 && rest[0] == "shadow-summary":
		if r.Method != http.MethodGet {
			s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "GET required", nil)
			return
		}
		s.handleShadowSummary(w, r, siteID)
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown role rules resource", nil)
	}
}

func (s *Server) handleUpdateRoleSettings(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims) {
	if !s.requireRoleAdmin(w, claims) {
		return
	}
	var body struct {
		Mode               string            `json:"mode"`
		VisitorRoleID      *string           `json:"visitor_role_id"`
		SeverityByZoneType map[string]string `json:"severity_by_zone_type"`
	}
	if !s.decodePersonBody(w, r, &body) {
		return
	}
	switch body.Mode {
	case ports.RoleModeOff, ports.RoleModeShadow, ports.RoleModeEnforce:
	default:
		s.writeError(w, http.StatusBadRequest, "INVALID_MODE", "mode must be off, shadow or enforce.", nil)
		return
	}
	settings := ports.SiteRoleSettings{SiteID: siteID, Mode: body.Mode}
	if body.VisitorRoleID != nil && *body.VisitorRoleID != "" {
		if _, err := uuid.Parse(*body.VisitorRoleID); err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_ROLE_ID", "The visitor role id is not valid.", nil)
			return
		}
		settings.VisitorRoleID = *body.VisitorRoleID
	}
	if body.SeverityByZoneType != nil {
		for zoneType, severity := range body.SeverityByZoneType {
			if !ports.ValidRoleZoneType(zoneType) {
				s.writeError(w, http.StatusBadRequest, "INVALID_SEVERITY", "Unknown zone type in severity_by_zone_type.", nil)
				return
			}
			switch severity {
			case ports.AlertSeverityRoutine, ports.AlertSeverityElevated, ports.AlertSeverityCritical:
			default:
				s.writeError(w, http.StatusBadRequest, "INVALID_SEVERITY", "Severity must be routine, elevated or critical.", nil)
				return
			}
		}
		settings.SeverityByZoneType = body.SeverityByZoneType
	}
	previous, _ := s.personRoles.RoleSettings(r.Context(), siteID)
	updated, err := s.personRoles.UpdateRoleSettings(r.Context(), siteID, settings, claims.UserID)
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "site or visitor role not found", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not save the role settings.", err)
		return
	}
	action := "ROLE_RULES_UPDATED"
	if previous.Mode != "" && previous.Mode != updated.Mode {
		action = "ROLE_RULES_MODE_CHANGED"
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, action, "role_rules", map[string]interface{}{
		"previous_mode": previous.Mode, "mode": updated.Mode,
		"visitor_role_id": updated.VisitorRoleID, "operator": claims.FullName,
	})
	s.writeJSON(w, http.StatusOK, roleSettingsJSON(updated))
}

func (s *Server) handleShadowSummary(w http.ResponseWriter, r *http.Request, siteID string) {
	to := time.Now().UTC()
	from := to.Add(-7 * 24 * time.Hour)
	q := r.URL.Query()
	if v := q.Get("from"); v != "" {
		parsed, err := time.Parse(time.RFC3339, v)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_RANGE", "from must be an RFC3339 timestamp.", nil)
			return
		}
		from = parsed
	}
	if v := q.Get("to"); v != "" {
		parsed, err := time.Parse(time.RFC3339, v)
		if err != nil {
			s.writeError(w, http.StatusBadRequest, "INVALID_RANGE", "to must be an RFC3339 timestamp.", nil)
			return
		}
		to = parsed
	}
	if !from.Before(to) || to.Sub(from) > 92*24*time.Hour {
		s.writeError(w, http.StatusBadRequest, "INVALID_RANGE", "The range must be positive and at most 92 days.", nil)
		return
	}
	sum, err := s.personRoles.ShadowSummary(r.Context(), siteID, from, to)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read the shadow summary.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":             siteID,
		"from":                from.UTC().Format(time.RFC3339),
		"to":                  to.UTC().Format(time.RFC3339),
		"would_violate":       sum.WouldViolate,
		"total_would_violate": sum.TotalWouldViol,
		"suppressed":          sum.Suppressed,
		"unknown_by_severity": sum.UnknownBySev,
		"total_unknown":       sum.TotalUnknown,
		"by_role":             sum.ByRole,
	})
}
