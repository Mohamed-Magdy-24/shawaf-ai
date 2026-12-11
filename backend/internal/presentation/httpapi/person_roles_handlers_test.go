package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// fakePersonRoles mirrors the role store contract in memory: seeded
// Worker/Management/Visitor per known site, system/assigned delete
// refusal, matrix zone existence, one-time alert resolution, visit
// expiry deleting the embedding.
type fakePersonRoles struct {
	knownSites map[string]bool
	zones      map[string]bool // site|zone id
	roles      map[string]*ports.PersonRole
	rules      map[string][]ports.RoleZoneRule // role id
	settings   map[string]*ports.SiteRoleSettings
	personRole map[string]string // site|person id -> role id
	alerts     map[string]*ports.UnknownAlert
	visits     map[string]*ports.Visit
	shadow     []ports.ShadowCounter
}

func newFakePersonRoles(sites ...string) *fakePersonRoles {
	f := &fakePersonRoles{
		knownSites: map[string]bool{}, zones: map[string]bool{},
		roles: map[string]*ports.PersonRole{}, rules: map[string][]ports.RoleZoneRule{},
		settings: map[string]*ports.SiteRoleSettings{}, personRole: map[string]string{},
		alerts: map[string]*ports.UnknownAlert{}, visits: map[string]*ports.Visit{},
	}
	for _, site := range sites {
		f.knownSites[site] = true
		f.seed(site)
	}
	return f
}

func (f *fakePersonRoles) seed(siteID string) {
	if _, ok := f.settings[siteID]; ok {
		return
	}
	worker := &ports.PersonRole{ID: uuid.NewString(), SiteID: siteID, Name: "Worker",
		IsSystem: true, DefaultAccess: ports.RoleAccessDenied,
		DefaultMaskRequired: true, DefaultHairnetRequired: true}
	management := &ports.PersonRole{ID: uuid.NewString(), SiteID: siteID, Name: "Management",
		IsSystem: true, DefaultAccess: ports.RoleAccessAllowed, SortOrder: 1}
	visitor := &ports.PersonRole{ID: uuid.NewString(), SiteID: siteID, Name: "Visitor",
		DefaultAccess: ports.RoleAccessDenied, DefaultMaskRequired: true,
		DefaultHairnetRequired: true, SortOrder: 2}
	f.roles[worker.ID], f.roles[management.ID], f.roles[visitor.ID] = worker, management, visitor
	f.settings[siteID] = &ports.SiteRoleSettings{SiteID: siteID, Mode: ports.RoleModeOff,
		VisitorRoleID: visitor.ID}
}

func (f *fakePersonRoles) roleByName(siteID, name string) *ports.PersonRole {
	for _, r := range f.roles {
		if r.SiteID == siteID && strings.EqualFold(r.Name, name) {
			return r
		}
	}
	return nil
}

func (f *fakePersonRoles) assignedCount(roleID string) int {
	n := 0
	for _, id := range f.personRole {
		if id == roleID {
			n++
		}
	}
	return n
}

func (f *fakePersonRoles) ListPersonRoles(_ context.Context, siteID string) ([]ports.PersonRole, error) {
	if !f.knownSites[siteID] {
		return nil, ports.ErrNotFound
	}
	out := []ports.PersonRole{}
	for _, r := range f.roles {
		if r.SiteID == siteID {
			role := *r
			role.AssignedCount = f.assignedCount(role.ID)
			out = append(out, role)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].SortOrder != out[j].SortOrder {
			return out[i].SortOrder < out[j].SortOrder
		}
		if out[i].Name != out[j].Name {
			return out[i].Name < out[j].Name
		}
		return out[i].ID < out[j].ID
	})
	return out, nil
}

func (f *fakePersonRoles) CreatePersonRole(_ context.Context, siteID string, role ports.PersonRole) (ports.PersonRole, error) {
	if !f.knownSites[siteID] {
		return ports.PersonRole{}, ports.ErrNotFound
	}
	if f.roleByName(siteID, role.Name) != nil {
		return ports.PersonRole{}, ports.ErrRoleExists
	}
	role.ID = uuid.NewString()
	role.SiteID = siteID
	stored := role
	f.roles[role.ID] = &stored
	return stored, nil
}

func (f *fakePersonRoles) UpdatePersonRole(_ context.Context, siteID, roleID string, patch ports.PersonRolePatch) (ports.PersonRole, error) {
	role, ok := f.roles[roleID]
	if !ok || role.SiteID != siteID {
		return ports.PersonRole{}, ports.ErrNotFound
	}
	if patch.Name != nil {
		if other := f.roleByName(siteID, *patch.Name); other != nil && other.ID != roleID {
			return ports.PersonRole{}, ports.ErrRoleExists
		}
		role.Name = *patch.Name
	}
	if patch.Description != nil {
		role.Description = *patch.Description
	}
	if patch.DefaultAccess != nil {
		role.DefaultAccess = *patch.DefaultAccess
	}
	if patch.DefaultMaskRequired != nil {
		role.DefaultMaskRequired = *patch.DefaultMaskRequired
	}
	if patch.DefaultHairnetRequired != nil {
		role.DefaultHairnetRequired = *patch.DefaultHairnetRequired
	}
	if patch.DwellLimitMin != nil {
		role.DwellLimitMin = *patch.DwellLimitMin
	}
	if patch.SortOrder != nil {
		role.SortOrder = *patch.SortOrder
	}
	return *role, nil
}

func (f *fakePersonRoles) DeletePersonRole(_ context.Context, siteID, roleID string) (ports.PersonRole, error) {
	role, ok := f.roles[roleID]
	if !ok || role.SiteID != siteID {
		return ports.PersonRole{}, ports.ErrNotFound
	}
	active := 0
	if f.settings[siteID] != nil && f.settings[siteID].VisitorRoleID == roleID {
		for _, v := range f.visits {
			if v.SiteID == siteID && v.Status == ports.VisitActive && v.ValidUntil.After(time.Now()) {
				active++
			}
		}
	}
	if role.IsSystem || f.assignedCount(roleID) > 0 || active > 0 {
		return ports.PersonRole{}, &ports.RoleInUseError{
			System: role.IsSystem, Persons: f.assignedCount(roleID), ActiveVisits: active}
	}
	delete(f.roles, roleID)
	delete(f.rules, roleID)
	if f.settings[siteID] != nil && f.settings[siteID].VisitorRoleID == roleID {
		f.settings[siteID].VisitorRoleID = ""
	}
	return *role, nil
}

func (f *fakePersonRoles) RoleRules(_ context.Context, siteID, roleID string) ([]ports.RoleZoneRule, error) {
	role, ok := f.roles[roleID]
	if !ok || role.SiteID != siteID {
		return nil, ports.ErrNotFound
	}
	return append([]ports.RoleZoneRule{}, f.rules[roleID]...), nil
}

func (f *fakePersonRoles) ReplaceRoleRules(_ context.Context, siteID, roleID string, rules []ports.RoleZoneRule) ([]ports.RoleZoneRule, error) {
	role, ok := f.roles[roleID]
	if !ok || role.SiteID != siteID {
		return nil, ports.ErrNotFound
	}
	for _, r := range rules {
		if r.ZoneID != "" && !f.zones[siteID+"|"+r.ZoneID] {
			return nil, ports.ErrNotFound
		}
	}
	stored := make([]ports.RoleZoneRule, 0, len(rules))
	for _, r := range rules {
		r.ID = uuid.NewString()
		r.RoleID = roleID
		stored = append(stored, r)
	}
	f.rules[roleID] = stored
	return stored, nil
}

func (f *fakePersonRoles) RoleSettings(_ context.Context, siteID string) (ports.SiteRoleSettings, error) {
	if !f.knownSites[siteID] {
		return ports.SiteRoleSettings{}, ports.ErrNotFound
	}
	return *f.settings[siteID], nil
}

func (f *fakePersonRoles) UpdateRoleSettings(_ context.Context, siteID string, settings ports.SiteRoleSettings, updatedBy string) (ports.SiteRoleSettings, error) {
	if !f.knownSites[siteID] {
		return ports.SiteRoleSettings{}, ports.ErrNotFound
	}
	if settings.VisitorRoleID != "" {
		role, ok := f.roles[settings.VisitorRoleID]
		if !ok || role.SiteID != siteID {
			return ports.SiteRoleSettings{}, ports.ErrNotFound
		}
	}
	settings.UpdatedBy = updatedBy
	stored := settings
	f.settings[siteID] = &stored
	return stored, nil
}

func (f *fakePersonRoles) AssignPersonRole(_ context.Context, siteID, personID, roleID string) (string, error) {
	role, ok := f.roles[roleID]
	if !ok || role.SiteID != siteID {
		return "", ports.ErrNotFound
	}
	key := siteID + "|" + personID
	previous, ok := f.personRole[key]
	if !ok {
		return "", ports.ErrNotFound
	}
	f.personRole[key] = roleID
	return previous, nil
}

func (f *fakePersonRoles) UpsertUnknownAlert(_ context.Context, siteID string, alert ports.UnknownAlert) (ports.UnknownAlert, bool, error) {
	if !f.knownSites[siteID] {
		return ports.UnknownAlert{}, false, ports.ErrNotFound
	}
	for _, existing := range f.alerts {
		if existing.SiteID == siteID && existing.EpisodeKey == alert.EpisodeKey {
			if existing.Status == ports.AlertPending {
				existing.LastSeenAt = alert.LastSeenAt
				existing.SightingCount = alert.SightingCount
				existing.Severity = alert.Severity
			}
			return *existing, false, nil
		}
	}
	alert.ID = uuid.NewString()
	alert.SiteID = siteID
	alert.Status = ports.AlertPending
	alert.HasEmbedding = alert.EmbeddingEnc != ""
	stored := alert
	f.alerts[alert.ID] = &stored
	return stored, true, nil
}

func (f *fakePersonRoles) ListUnknownAlerts(_ context.Context, siteID string, filter ports.UnknownAlertFilter) ([]ports.UnknownAlert, error) {
	out := []ports.UnknownAlert{}
	for _, a := range f.alerts {
		if a.SiteID != siteID {
			continue
		}
		if filter.Status != "" && a.Status != filter.Status {
			continue
		}
		out = append(out, *a)
	}
	return out, nil
}

func (f *fakePersonRoles) FindUnknownAlert(_ context.Context, siteID, alertID string) (ports.UnknownAlert, error) {
	a, ok := f.alerts[alertID]
	if !ok || a.SiteID != siteID {
		return ports.UnknownAlert{}, ports.ErrNotFound
	}
	return *a, nil
}

func (f *fakePersonRoles) pendingAlert(siteID, alertID string) (*ports.UnknownAlert, error) {
	a, ok := f.alerts[alertID]
	if !ok || a.SiteID != siteID {
		return nil, ports.ErrNotFound
	}
	if a.Status != ports.AlertPending {
		return nil, &ports.AlertResolvedError{Status: a.Status}
	}
	return a, nil
}

func (f *fakePersonRoles) ResolveUnknownAlertEnroll(_ context.Context, siteID, alertID string, person ports.Person, embeddingEnc, resolvedBy string) (ports.Person, ports.UnknownAlert, error) {
	a, err := f.pendingAlert(siteID, alertID)
	if err != nil {
		return ports.Person{}, ports.UnknownAlert{}, err
	}
	if person.RoleID == "" {
		person.RoleID = f.roleByName(siteID, "Worker").ID
	} else if role, ok := f.roles[person.RoleID]; !ok || role.SiteID != siteID {
		return ports.Person{}, ports.UnknownAlert{}, ports.ErrNotFound
	}
	person.ID = uuid.NewString()
	person.SiteID = siteID
	person.RoleName = f.roles[person.RoleID].Name
	person.HasEmbedding = embeddingEnc != "" || a.EmbeddingEnc != ""
	f.personRole[siteID+"|"+person.ID] = person.RoleID
	a.Status = ports.AlertEnrolled
	a.ResolvedPersonID = person.ID
	a.ResolvedBy = resolvedBy
	a.EmbeddingEnc = ""
	a.HasEmbedding = false
	return person, *a, nil
}

func (f *fakePersonRoles) ResolveUnknownAlertVisit(_ context.Context, siteID, alertID string, visit ports.Visit, resolvedBy string) (ports.Visit, ports.UnknownAlert, error) {
	a, err := f.pendingAlert(siteID, alertID)
	if err != nil {
		return ports.Visit{}, ports.UnknownAlert{}, err
	}
	visit.ID = uuid.NewString()
	visit.SiteID = siteID
	visit.Status = ports.VisitActive
	visit.OriginAlertID = alertID
	visit.EmbeddingEnc = a.EmbeddingEnc
	visit.HasEmbedding = a.EmbeddingEnc != ""
	stored := visit
	f.visits[visit.ID] = &stored
	a.Status = ports.AlertVisit
	a.ResolvedVisitID = visit.ID
	a.ResolvedBy = resolvedBy
	a.EmbeddingEnc = ""
	a.HasEmbedding = false
	return stored, *a, nil
}

func (f *fakePersonRoles) DismissUnknownAlert(_ context.Context, siteID, alertID, reason, resolvedBy string) (ports.UnknownAlert, error) {
	a, err := f.pendingAlert(siteID, alertID)
	if err != nil {
		return ports.UnknownAlert{}, err
	}
	a.Status = ports.AlertDismissed
	a.DismissReason = reason
	a.ResolvedBy = resolvedBy
	a.EmbeddingEnc = ""
	a.HasEmbedding = false
	return *a, nil
}

func (f *fakePersonRoles) AutoCancelUnknownAlert(_ context.Context, siteID, episodeKey string) (bool, error) {
	for _, a := range f.alerts {
		if a.SiteID == siteID && a.EpisodeKey == episodeKey && a.Status == ports.AlertPending {
			a.Status = ports.AlertAutoCancelled
			a.DismissReason = "identified_later"
			a.EmbeddingEnc = ""
			a.HasEmbedding = false
			return true, nil
		}
	}
	return false, nil
}

func (f *fakePersonRoles) ListVisits(_ context.Context, siteID string) ([]ports.Visit, error) {
	out := []ports.Visit{}
	for _, v := range f.visits {
		if v.SiteID == siteID {
			out = append(out, *v)
		}
	}
	return out, nil
}

func (f *fakePersonRoles) CreateVisit(_ context.Context, siteID string, visit ports.Visit, embeddingEnc string) (ports.Visit, error) {
	if !f.knownSites[siteID] {
		return ports.Visit{}, ports.ErrNotFound
	}
	visit.ID = uuid.NewString()
	visit.SiteID = siteID
	visit.Status = ports.VisitActive
	visit.EmbeddingEnc = embeddingEnc
	visit.HasEmbedding = embeddingEnc != ""
	stored := visit
	f.visits[visit.ID] = &stored
	return stored, nil
}

func (f *fakePersonRoles) EndVisit(_ context.Context, siteID, visitID string) (ports.Visit, error) {
	v, ok := f.visits[visitID]
	if !ok || v.SiteID != siteID {
		return ports.Visit{}, ports.ErrNotFound
	}
	if v.Status == ports.VisitActive {
		v.Status = ports.VisitEnded
	}
	v.EmbeddingEnc = ""
	v.HasEmbedding = false
	return *v, nil
}

func (f *fakePersonRoles) ExpireVisits(_ context.Context, siteID string, now time.Time) ([]ports.Visit, error) {
	out := []ports.Visit{}
	for _, v := range f.visits {
		if v.SiteID == siteID && v.Status == ports.VisitActive && !v.ValidUntil.After(now) {
			v.Status = ports.VisitExpired
			v.EmbeddingEnc = ""
			v.HasEmbedding = false
			out = append(out, *v)
		}
	}
	return out, nil
}

func (f *fakePersonRoles) RecordShadowCounters(_ context.Context, siteID string, _ time.Time, counters []ports.ShadowCounter) error {
	if !f.knownSites[siteID] {
		return ports.ErrNotFound
	}
	f.shadow = append(f.shadow, counters...)
	return nil
}

func (f *fakePersonRoles) ShadowSummary(_ context.Context, siteID string, from, to time.Time) (ports.ShadowSummary, error) {
	sum := ports.ShadowSummary{SiteID: siteID, From: from, To: to,
		WouldViolate: map[string]int64{}, UnknownBySev: map[string]int64{}, ByRole: map[string]int64{}}
	for _, c := range f.shadow {
		switch c.Outcome {
		case "would_violate":
			sum.WouldViolate[c.RuleCode] += c.Count
			sum.TotalWouldViol += c.Count
			sum.ByRole[c.RoleName] += c.Count
		case "suppressed":
			sum.Suppressed += c.Count
		case "unknown_alert":
			sum.UnknownBySev[c.Severity] += c.Count
			sum.TotalUnknown += c.Count
		}
	}
	return sum, nil
}

func (f *fakePersonRoles) RoleRelayData(_ context.Context, siteID string, now time.Time) (ports.RoleRelayData, error) {
	if !f.knownSites[siteID] {
		return ports.RoleRelayData{}, ports.ErrNotFound
	}
	out := ports.RoleRelayData{Settings: *f.settings[siteID],
		Roles: []ports.PersonRole{}, Rules: []ports.RoleZoneRule{}, Visits: []ports.Visit{}}
	for _, r := range f.roles {
		if r.SiteID == siteID {
			out.Roles = append(out.Roles, *r)
			out.Rules = append(out.Rules, f.rules[r.ID]...)
		}
	}
	for _, v := range f.visits {
		if v.SiteID == siteID && v.Status == ports.VisitActive &&
			!v.ValidFrom.After(now) && v.ValidUntil.After(now) && v.EmbeddingEnc != "" {
			out.Visits = append(out.Visits, *v)
		}
	}
	// Mirror the postgres ORDER BY contract: map iteration order must
	// never leak into the relay document (its version hashes it whole).
	sort.Slice(out.Roles, func(i, j int) bool {
		if out.Roles[i].SortOrder != out.Roles[j].SortOrder {
			return out.Roles[i].SortOrder < out.Roles[j].SortOrder
		}
		if out.Roles[i].Name != out.Roles[j].Name {
			return out.Roles[i].Name < out.Roles[j].Name
		}
		return out.Roles[i].ID < out.Roles[j].ID
	})
	sort.Slice(out.Rules, func(i, j int) bool { return out.Rules[i].ID < out.Rules[j].ID })
	sort.Slice(out.Visits, func(i, j int) bool {
		if !out.Visits[i].ValidUntil.Equal(out.Visits[j].ValidUntil) {
			return out.Visits[i].ValidUntil.Before(out.Visits[j].ValidUntil)
		}
		return out.Visits[i].ID < out.Visits[j].ID
	})
	return out, nil
}

func rolesServer(t *testing.T) (*Server, *fakePersonRoles) {
	t.Helper()
	reg := newFakePersonRegistry(personSiteA)
	s := personServer(t, reg)
	f := newFakePersonRoles(personSiteA)
	s.personRoles = f
	s.siteStore = &fakeSiteStore{ids: []string{personSiteA}}
	return s, f
}

func rolesRequest(s *Server, req *http.Request, path string) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	parts := personParts(path)
	switch parts[4] {
	case "person-roles":
		s.handleSitePersonRoles(rec, req, personSiteA, parts)
	case "role-rules":
		s.handleSiteRoleRules(rec, req, personSiteA, parts)
	case "unknown-alerts":
		s.handleSiteUnknownAlerts(rec, req, personSiteA, parts)
	case "visits":
		s.handleSiteVisits(rec, req, personSiteA, parts)
	}
	return rec
}

func adminRequest(t *testing.T, method, path string, body interface{}) *http.Request {
	t.Helper()
	var req *http.Request
	if body != nil {
		req = httptest.NewRequest(method, path, jsonBody(t, body))
	} else {
		req = httptest.NewRequest(method, path, nil)
	}
	return req.WithContext(withPersonAdmin(personSiteA).Context())
}

func TestPersonRolesSeededAndGuards(t *testing.T) {
	s, f := rolesServer(t)
	base := "/api/v1/sites/" + personSiteA + "/person-roles"

	rec := rolesRequest(s, adminRequest(t, http.MethodGet, base, nil), base)
	if rec.Code != http.StatusOK {
		t.Fatalf("list roles: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	roles, _ := decodeBody(t, rec)["roles"].([]interface{})
	if len(roles) != 3 {
		t.Fatalf("seeded roles: want 3, got %v", roles)
	}

	// System roles cannot be deleted; the 409 says why.
	worker := f.roleByName(personSiteA, "Worker")
	rec = rolesRequest(s, adminRequest(t, http.MethodDelete, base+"/"+worker.ID, nil), base+"/"+worker.ID)
	if rec.Code != http.StatusConflict {
		t.Fatalf("delete system role: want 409, got %d", rec.Code)
	}

	// Duplicate name (case-insensitive) conflicts.
	rec = rolesRequest(s, adminRequest(t, http.MethodPost, base, map[string]interface{}{
		"name": "worker",
	}), base)
	if rec.Code != http.StatusConflict {
		t.Fatalf("duplicate role name: want 409, got %d (%s)", rec.Code, rec.Body.String())
	}

	// A custom role with a person assigned cannot be deleted.
	rec = rolesRequest(s, adminRequest(t, http.MethodPost, base, map[string]interface{}{
		"name": "Contractor", "default_access": "denied",
	}), base)
	if rec.Code != http.StatusCreated {
		t.Fatalf("create role: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	contractorID, _ := decodeBody(t, rec)["id"].(string)
	f.personRole[personSiteA+"|person-1"] = contractorID
	rec = rolesRequest(s, adminRequest(t, http.MethodDelete, base+"/"+contractorID, nil), base+"/"+contractorID)
	if rec.Code != http.StatusConflict {
		t.Fatalf("delete assigned role: want 409, got %d", rec.Code)
	}
	delete(f.personRole, personSiteA+"|person-1")
	rec = rolesRequest(s, adminRequest(t, http.MethodDelete, base+"/"+contractorID, nil), base+"/"+contractorID)
	if rec.Code != http.StatusOK {
		t.Fatalf("delete free role: want 200, got %d", rec.Code)
	}

	// Matrix writes are admin-only: an operator gets 403.
	req := httptest.NewRequest(http.MethodPut, base+"/"+worker.ID+"/rules",
		jsonBody(t, map[string]interface{}{"rules": []interface{}{}}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := rolesRequest(s, req, base+"/"+worker.ID+"/rules"); rec.Code != http.StatusForbidden {
		t.Fatalf("operator matrix write: want 403, got %d", rec.Code)
	}
}

func TestRoleMatrixReplaceValidation(t *testing.T) {
	s, f := rolesServer(t)
	worker := f.roleByName(personSiteA, "Worker")
	path := "/api/v1/sites/" + personSiteA + "/person-roles/" + worker.ID + "/rules"

	// Unknown specific zone: refused, nothing stored.
	rec := rolesRequest(s, adminRequest(t, http.MethodPut, path, map[string]interface{}{
		"rules": []interface{}{
			map[string]interface{}{"zone_id": "no-such-zone", "access": "allowed"},
		},
	}), path)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("unknown zone cell: want 404, got %d (%s)", rec.Code, rec.Body.String())
	}
	if len(f.rules[worker.ID]) != 0 {
		t.Fatal("unknown zone cell stored rules")
	}

	// A cell with no settings is meaningless.
	rec = rolesRequest(s, adminRequest(t, http.MethodPut, path, map[string]interface{}{
		"rules": []interface{}{map[string]interface{}{"zone_type": "ppe_required"}},
	}), path)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("empty cell: want 400, got %d", rec.Code)
	}

	// Whole-matrix replace: zone-type cell plus a known specific zone.
	f.zones[personSiteA+"|line-1"] = true
	rec = rolesRequest(s, adminRequest(t, http.MethodPut, path, map[string]interface{}{
		"rules": []interface{}{
			map[string]interface{}{"zone_type": "ppe_required", "mask_required": true, "hairnet_required": true},
			map[string]interface{}{"zone_id": "line-1", "access": "allowed",
				"schedule": map[string]interface{}{"windows": []interface{}{
					map[string]interface{}{"days": []int{0, 1, 2, 3, 4}, "start_min": 360, "end_min": 1080},
				}}},
		},
	}), path)
	if rec.Code != http.StatusOK {
		t.Fatalf("replace matrix: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	if len(f.rules[worker.ID]) != 2 {
		t.Fatalf("stored rules: want 2, got %d", len(f.rules[worker.ID]))
	}

	// Cross-site role id: the other site's role is invisible here.
	other := newFakePersonRoles(personSiteB)
	foreign := other.roleByName(personSiteB, "Worker")
	foreignPath := "/api/v1/sites/" + personSiteA + "/person-roles/" + foreign.ID + "/rules"
	rec = rolesRequest(s, adminRequest(t, http.MethodGet, foreignPath, nil), foreignPath)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("cross-site role: want 404, got %d", rec.Code)
	}
}

func TestUnknownAlertResolutionLifecycle(t *testing.T) {
	s, f := rolesServer(t)
	base := "/api/v1/sites/" + personSiteA + "/unknown-alerts"

	// Edge ingestion is idempotent by episode key.
	now := time.Now().UTC()
	alertBody := map[string]interface{}{
		"site_id": personSiteA, "episode_key": "ep-1", "zone_id": "line-1",
		"zone_name": "Line 1", "zone_type": "ppe_required", "camera_id": "cam1",
		"severity": "elevated", "identity_status": "not_enrolled",
		"snapshot_path": personSiteA + "/alerts/ep-1.jpg",
		"first_seen_at": now.Format(time.RFC3339), "last_seen_at": now.Format(time.RFC3339),
		"sighting_count": 1, "rules_version": "v1",
	}
	for i, want := range []int{http.StatusCreated, http.StatusOK} {
		req := httptest.NewRequest(http.MethodPost, "/api/v1/edge/unknown-alerts", jsonBody(t, alertBody))
		rec := httptest.NewRecorder()
		s.handleEdgeUnknownAlert(rec, req)
		if rec.Code != want {
			t.Fatalf("edge alert %d: want %d, got %d (%s)", i, want, rec.Code, rec.Body.String())
		}
	}
	if len(f.alerts) != 1 {
		t.Fatalf("alerts stored: want 1, got %d", len(f.alerts))
	}
	var alertID string
	for id := range f.alerts {
		alertID = id
	}

	// Dismiss requires a reason, then resolves exactly once.
	rec := rolesRequest(s, adminRequest(t, http.MethodPost, base+"/"+alertID+"/dismiss",
		map[string]interface{}{"reason": ""}), base+"/"+alertID+"/dismiss")
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("dismiss without reason: want 400, got %d", rec.Code)
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodPost, base+"/"+alertID+"/dismiss",
		map[string]interface{}{"reason": "known contractor, badge checked"}), base+"/"+alertID+"/dismiss")
	if rec.Code != http.StatusOK {
		t.Fatalf("dismiss: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodPost, base+"/"+alertID+"/enroll",
		map[string]interface{}{"business_id": "E-9", "full_name": "Late Enroll"}), base+"/"+alertID+"/enroll")
	if rec.Code != http.StatusConflict {
		t.Fatalf("enroll after dismiss: want 409, got %d", rec.Code)
	}
	errBody, _ := decodeBody(t, rec)["error"].(map[string]interface{})
	details, _ := errBody["details"].(map[string]interface{})
	if details["status"] != "dismissed" {
		t.Fatalf("409 should carry current status: %v", errBody)
	}

	// A second alert marked as visit transfers the embedding; expiry
	// deletes it.
	stored, _, err := f.UpsertUnknownAlert(context.Background(), personSiteA, ports.UnknownAlert{
		EpisodeKey: "ep-2", Severity: ports.AlertSeverityRoutine,
		IdentityStatus: ports.IdentityNotEnrolled, EmbeddingEnc: "enc:person:v1:sealed",
		FirstSeenAt: now, LastSeenAt: now, SightingCount: 1,
	})
	if err != nil {
		t.Fatal(err)
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodPost, base+"/"+stored.ID+"/visit",
		map[string]interface{}{"visitor_name": "Guest", "host_name": "Sara"}), base+"/"+stored.ID+"/visit")
	if rec.Code != http.StatusCreated {
		t.Fatalf("mark visit: want 201, got %d (%s)", rec.Code, rec.Body.String())
	}
	visit := decodeBody(t, rec)["visit"].(map[string]interface{})
	if visit["has_embedding"] != true {
		t.Fatalf("visit should carry the alert embedding: %v", visit)
	}
	visitID, _ := visit["id"].(string)
	f.visits[visitID].ValidUntil = now.Add(-time.Minute)
	if n := s.SweepVisitExpiry(context.Background()); n != 1 {
		t.Fatalf("expiry sweep: want 1, got %d", n)
	}
	if f.visits[visitID].EmbeddingEnc != "" || f.visits[visitID].Status != ports.VisitExpired {
		t.Fatal("expired visit kept its embedding or status")
	}
}

func TestRoleSettingsAndShadowSummary(t *testing.T) {
	s, _ := rolesServer(t)
	base := "/api/v1/sites/" + personSiteA + "/role-rules"

	rec := rolesRequest(s, adminRequest(t, http.MethodGet, base+"/settings", nil), base+"/settings")
	if rec.Code != http.StatusOK {
		t.Fatalf("settings: want 200, got %d", rec.Code)
	}
	settings := decodeBody(t, rec)
	if settings["mode"] != "off" {
		t.Fatalf("default mode: want off, got %v", settings["mode"])
	}
	severity := settings["severity_by_zone_type"].(map[string]interface{})
	if severity["restricted_entry"] != "critical" || severity["ppe_required"] != "elevated" {
		t.Fatalf("severity seeds wrong: %v", severity)
	}

	// Mode change is admin-only.
	req := httptest.NewRequest(http.MethodPut, base+"/settings",
		jsonBody(t, map[string]interface{}{"mode": "shadow"}))
	req = req.WithContext(withOperator(personSiteA).Context())
	if rec := rolesRequest(s, req, base+"/settings"); rec.Code != http.StatusForbidden {
		t.Fatalf("operator mode change: want 403, got %d", rec.Code)
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodPut, base+"/settings",
		map[string]interface{}{"mode": "shadow"}), base+"/settings")
	if rec.Code != http.StatusOK || decodeBody(t, rec)["mode"] != "shadow" {
		t.Fatalf("admin mode change: got %d (%s)", rec.Code, rec.Body.String())
	}

	// Shadow counters round-trip through the edge endpoint and summary.
	req = httptest.NewRequest(http.MethodPost, "/api/v1/edge/role-rule-shadow", jsonBody(t, map[string]interface{}{
		"site_id": personSiteA,
		"counters": []interface{}{
			map[string]interface{}{"outcome": "would_violate", "rule_code": "ppe_mask_missing",
				"role_name": "Worker", "count": 7},
			map[string]interface{}{"outcome": "suppressed", "count": 3},
			map[string]interface{}{"outcome": "unknown_alert", "severity": "critical", "count": 2},
		},
	}))
	rec = httptest.NewRecorder()
	s.handleEdgeRoleShadow(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("shadow ingest: want 200, got %d (%s)", rec.Code, rec.Body.String())
	}
	rec = rolesRequest(s, adminRequest(t, http.MethodGet, base+"/shadow-summary", nil), base+"/shadow-summary")
	summary := decodeBody(t, rec)
	if summary["total_would_violate"] != float64(7) || summary["suppressed"] != float64(3) ||
		summary["total_unknown"] != float64(2) {
		t.Fatalf("shadow summary wrong: %v", summary)
	}
}

func TestEdgeRegistryRelayCarriesRoles(t *testing.T) {
	s, f := rolesServer(t)
	worker := f.roleByName(personSiteA, "Worker")
	allowed := ports.RoleAccessAllowed
	f.rules[worker.ID] = []ports.RoleZoneRule{
		{ID: uuid.NewString(), RoleID: worker.ID, ZoneType: "ppe_required", Access: &allowed},
	}

	get := func() map[string]interface{} {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/edge/person-registry?site_id="+personSiteA, nil)
		rec := httptest.NewRecorder()
		s.handleEdgePersonRegistry(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("relay: want 200, got %d (%s)", rec.Code, rec.Body.String())
		}
		return decodeBody(t, rec)
	}
	doc := get()
	if doc["mode"] != "off" {
		t.Fatalf("relay mode: want off, got %v", doc["mode"])
	}
	if roles, _ := doc["roles"].([]interface{}); len(roles) != 3 {
		t.Fatalf("relay roles: want 3, got %v", doc["roles"])
	}
	if rules, _ := doc["rules"].([]interface{}); len(rules) != 1 {
		t.Fatalf("relay rules: want 1, got %v", doc["rules"])
	}
	version1, _ := doc["version"].(string)
	if version1 == "" {
		t.Fatal("relay version missing")
	}
	if again := get()["version"]; again != version1 {
		t.Fatal("relay version moved without a change")
	}
	// A mode change moves the whole-document version.
	f.settings[personSiteA].Mode = ports.RoleModeShadow
	if changed := get()["version"]; changed == version1 {
		t.Fatal("relay version did not move on mode change")
	}
}
