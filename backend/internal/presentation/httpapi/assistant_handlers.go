package httpapi

import (
	"errors"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/assistant"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Assistant chat (site-scoped, behind withSiteAuth in routes.go):
//
//	POST /sites/{id}/assistant/chat                  {message}
//	POST /sites/{id}/assistant/actions/{id}/confirm  (admin, single-use)
//	POST /sites/{id}/assistant/actions/{id}/reject
//
// Understanding is the deterministic parser in domain/assistant (English +
// Egyptian Arabic). Answers are computed from the same stores the pages
// read — violations, production, zones, roles, learning, teaching — and
// say "unavailable" rather than inventing a number. A write intent never
// executes from chat text: it returns a proposal (assistant_actions row,
// 10-minute expiry, bound to the proposing actor) that an admin confirms
// in a second, explicit request. Every proposal and execution is audited;
// the raw message is not stored.

const assistantActionTTL = 10 * time.Minute

func (s *Server) handleSiteAssistant(w http.ResponseWriter, r *http.Request, siteID string, parts []string) {
	rest := parts[5:]
	switch {
	case len(rest) == 1 && rest[0] == "chat" && r.Method == http.MethodPost:
		s.handleAssistantChat(w, r, siteID)
	case len(rest) == 3 && rest[0] == "actions" && rest[2] == "confirm" && r.Method == http.MethodPost:
		s.handleAssistantConfirm(w, r, siteID, rest[1])
	case len(rest) == 3 && rest[0] == "actions" && rest[2] == "reject" && r.Method == http.MethodPost:
		s.handleAssistantReject(w, r, siteID, rest[1])
	default:
		s.writeError(w, http.StatusNotFound, "NOT_FOUND", "unknown assistant resource", nil)
	}
}

func (s *Server) assistantCatalog(r *http.Request, siteID string) assistant.Catalog {
	cat := assistant.Catalog{}
	if s.floorPlan != nil {
		if zones, err := s.floorPlan.ListFloorZones(r.Context(), siteID); err == nil {
			for _, z := range zones {
				if z.Name != "" {
					cat.Zones = append(cat.Zones, z.Name)
				}
			}
		}
	}
	if s.teaching != nil {
		if classes, err := s.teaching.ListTeachingClasses(r.Context(), siteID); err == nil {
			for _, c := range classes {
				cat.Classes = append(cat.Classes, c.DisplayName)
				cat.Classes = append(cat.Classes, c.Synonyms...)
			}
		}
	}
	return cat
}

func windowLabel(cmd assistant.Command) string {
	if cmd.Yesterday {
		return "yesterday"
	}
	if cmd.Days == 1 {
		return "today"
	}
	return fmt.Sprintf("the last %d days", cmd.Days)
}

// violationWindow returns [start,end) in the site's timezone.
func (s *Server) violationWindow(r *http.Request, siteID string, cmd assistant.Command) (time.Time, time.Time) {
	loc := s.siteLocation(r.Context(), siteID)
	now := time.Now().In(loc)
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	if cmd.Yesterday {
		return today.AddDate(0, 0, -1), today
	}
	return today.AddDate(0, 0, -(cmd.Days - 1)), today.AddDate(0, 0, 1)
}

func (s *Server) assistantViolations(w http.ResponseWriter, r *http.Request, siteID string, cmd assistant.Command, list bool) {
	if s.violations == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Violation data is unavailable on this server.", nil))
		return
	}
	start, end := s.violationWindow(r, siteID, cmd)
	recs, err := s.violations.ListViolations(r.Context(), siteID,
		ports.ViolationFilter{DayStart: start, DayEnd: end})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read violations.", err)
		return
	}
	byType := map[string]int{}
	matched := []ports.ViolationRecord{}
	for _, rec := range recs {
		if cmd.Subject != "" && !strings.Contains(strings.ToLower(rec.Type), cmd.Subject) {
			continue
		}
		matched = append(matched, rec)
		byType[rec.Type]++
	}
	sort.Slice(matched, func(i, j int) bool { return matched[i].CreatedAt.After(matched[j].CreatedAt) })
	subject := "violations"
	if cmd.Subject != "" {
		subject = cmd.Subject + " violations"
	}
	answer := fmt.Sprintf("%d %s %s.", len(matched), subject, windowLabel(cmd))
	data := map[string]interface{}{"count": len(matched), "by_type": byType,
		"from": start.UTC().Format(time.RFC3339), "to": end.UTC().Format(time.RFC3339)}
	if list {
		items := []interface{}{}
		for _, rec := range matched {
			if len(items) >= 10 {
				break
			}
			items = append(items, map[string]interface{}{
				"id": rec.ID, "type": rec.Type, "status": rec.Status,
				"camera_name": rec.CameraName, "zone_name": rec.ZoneName,
				"person_name": rec.PersonName,
				"created_at":  rec.CreatedAt.UTC().Format(time.RFC3339),
			})
		}
		data["items"] = items
	}
	s.writeJSON(w, http.StatusOK, chatReply(cmd, answer, data))
}

func chatReply(cmd assistant.Command, answer string, data map[string]interface{}) map[string]interface{} {
	out := map[string]interface{}{"intent": string(cmd.Intent), "answer": answer}
	if data != nil {
		out["data"] = data
	}
	return out
}

func (s *Server) handleAssistantChat(w http.ResponseWriter, r *http.Request, siteID string) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	var body struct {
		Message string `json:"message"`
	}
	if !decodeTeachingJSON(w, r, &body) || len([]rune(body.Message)) > 1000 {
		s.writeError(w, http.StatusBadRequest, "INVALID_MESSAGE", "message is required (max 1000 characters).", nil)
		return
	}
	cmd := assistant.Parse(body.Message, s.assistantCatalog(r, siteID))

	switch cmd.Intent {
	case assistant.IntentHelp:
		s.writeJSON(w, http.StatusOK, chatReply(cmd,
			"Ask me about live data: \"how many mask violations today\", \"cartons this week\", "+
				"\"list zones\", \"list roles\", \"model status\", \"teaching readiness\". "+
				"Teach me: \"teach a class called damaged pallet\", then \"assign damaged pallet to Warehouse\". "+
				"Writes always ask for your confirmation first.", nil))
	case assistant.IntentClarify:
		s.writeJSON(w, http.StatusOK, chatReply(cmd, strings.Join(cmd.Clarify, " "), nil))
	case assistant.IntentViolationsCount:
		s.assistantViolations(w, r, siteID, cmd, false)
	case assistant.IntentViolationsList:
		s.assistantViolations(w, r, siteID, cmd, true)
	case assistant.IntentProductionCount:
		s.assistantProduction(w, r, siteID, cmd)
	case assistant.IntentZonesList:
		s.assistantZones(w, r, siteID, cmd)
	case assistant.IntentRolesList:
		s.assistantRoles(w, r, siteID, cmd)
	case assistant.IntentLearningStatus:
		s.assistantLearning(w, r, siteID, cmd)
	case assistant.IntentTeachingStatus:
		s.assistantTeaching(w, r, siteID, cmd)
	case assistant.IntentCreateClass, assistant.IntentAssignClass, assistant.IntentRequestRetrain:
		s.assistantPropose(w, r, siteID, claims, cmd)
	default:
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "I could not map that to live data or a governed action.", nil))
	}
}

func (s *Server) assistantProduction(w http.ResponseWriter, r *http.Request, siteID string, cmd assistant.Command) {
	if s.production == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Production counts are unavailable on this server.", nil))
		return
	}
	start, end := s.violationWindow(r, siteID, cmd)
	rows, _, err := s.production.ProductionSnapshots(r.Context(), siteID, start, end)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read production counts.", err)
		return
	}
	totals := map[string]int{"raw_cakes": 0, "raw_rejects": 0, "bags": 0,
		"packing_rejects": 0, "cartons_sealed": 0, "rejects": 0}
	for _, row := range rows {
		totals["raw_cakes"] += row.RawCakes
		totals["raw_rejects"] += row.RawRejects
		totals["bags"] += row.Bags
		totals["packing_rejects"] += row.PackingRejects
		totals["cartons_sealed"] += row.CartonsSealed
	}
	totals["rejects"] = totals["raw_rejects"] + totals["packing_rejects"]
	if len(rows) == 0 {
		s.writeJSON(w, http.StatusOK, chatReply(cmd,
			fmt.Sprintf("No production windows were reported %s, so there is no count to give.", windowLabel(cmd)),
			map[string]interface{}{"windows": 0, "totals": totals}))
		return
	}
	answer := fmt.Sprintf("%s: %d cartons sealed, %d bags, %d raw cakes, %d rejects (%d reported windows).",
		windowLabel(cmd), totals["cartons_sealed"], totals["bags"], totals["raw_cakes"], totals["rejects"], len(rows))
	if cmd.Subject != "" {
		answer = fmt.Sprintf("%d %s %s (%d reported windows).",
			totals[cmd.Subject], strings.ReplaceAll(cmd.Subject, "_", " "), windowLabel(cmd), len(rows))
	}
	s.writeJSON(w, http.StatusOK, chatReply(cmd, answer,
		map[string]interface{}{"windows": len(rows), "totals": totals}))
}

func (s *Server) assistantZones(w http.ResponseWriter, r *http.Request, siteID string, cmd assistant.Command) {
	if s.floorPlan == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Zone data is unavailable on this server.", nil))
		return
	}
	zones, err := s.floorPlan.ListFloorZones(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read zones.", err)
		return
	}
	items := []interface{}{}
	names := []string{}
	for _, z := range zones {
		items = append(items, map[string]interface{}{"id": z.ID, "name": z.Name, "type": z.Type})
		names = append(names, z.Name)
	}
	answer := "No floor zones are defined for this site yet."
	if len(names) > 0 {
		answer = fmt.Sprintf("%d zones: %s.", len(names), strings.Join(names, ", "))
	}
	s.writeJSON(w, http.StatusOK, chatReply(cmd, answer, map[string]interface{}{"zones": items}))
}

func (s *Server) assistantRoles(w http.ResponseWriter, r *http.Request, siteID string, cmd assistant.Command) {
	if s.personRoles == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Role data is unavailable on this server.", nil))
		return
	}
	roles, err := s.personRoles.ListPersonRoles(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read roles.", err)
		return
	}
	items := []interface{}{}
	names := []string{}
	for _, role := range roles {
		items = append(items, map[string]interface{}{
			"id": role.ID, "name": role.Name, "default_access": role.DefaultAccess})
		names = append(names, role.Name)
	}
	answer := "No person roles are defined for this site yet."
	if len(names) > 0 {
		answer = fmt.Sprintf("%d roles: %s. Assign people and zone rules on the Roles page.", len(names), strings.Join(names, ", "))
	}
	s.writeJSON(w, http.StatusOK, chatReply(cmd, answer, map[string]interface{}{"roles": items}))
}

func (s *Server) assistantLearning(w http.ResponseWriter, r *http.Request, siteID string, cmd assistant.Command) {
	if s.learning == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Model learning data is unavailable on this server.", nil))
		return
	}
	counts, err := s.learning.ReviewCounts(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read model learning status.", err)
		return
	}
	state, recorded, err := s.learning.ModelState(r.Context())
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read model status.", err)
		return
	}
	answer := fmt.Sprintf("Review queue: %d pending, %d confirmed, %d rejected, %d corrected.",
		counts.Pending, counts.Confirmed, counts.Rejected, counts.Corrected)
	data := map[string]interface{}{"review_counts": map[string]int{
		"pending": counts.Pending, "confirmed": counts.Confirmed,
		"rejected": counts.Rejected, "corrected": counts.Corrected}}
	if recorded && state.ProductionVersion != "" {
		answer += fmt.Sprintf(" Production model %s.", state.ProductionVersion)
		data["production_version"] = state.ProductionVersion
	} else {
		answer += " No production model version is recorded yet."
	}
	if recorded && state.CandidateVersion != "" {
		answer += fmt.Sprintf(" Candidate %s is %s.", state.CandidateVersion, state.CandidateStatus)
		data["candidate_version"] = state.CandidateVersion
		data["candidate_status"] = state.CandidateStatus
	}
	s.writeJSON(w, http.StatusOK, chatReply(cmd, answer, data))
}

func (s *Server) assistantTeaching(w http.ResponseWriter, r *http.Request, siteID string, cmd assistant.Command) {
	if s.teaching == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Teaching data is unavailable on this server.", nil))
		return
	}
	rows, err := s.teaching.TeachingReadiness(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not read teaching readiness.", err)
		return
	}
	if len(rows) == 0 {
		s.writeJSON(w, http.StatusOK, chatReply(cmd,
			"No taught classes yet. Say \"teach a class called …\" or open Teaching to define one.", nil))
		return
	}
	parts := []string{}
	for _, row := range rows {
		parts = append(parts, fmt.Sprintf("%s: %d approved train, %d gold, %d pending",
			row.DisplayName, row.ApprovedTrain, row.ApprovedGold, row.Pending))
	}
	s.writeJSON(w, http.StatusOK, chatReply(cmd, strings.Join(parts, "; ")+".",
		map[string]interface{}{"classes": readinessJSON(rows, learningRetrainThreshold())}))
}

// assistantPropose stores a write as a confirmable proposal. It validates
// the target now (so the summary is truthful) and again at confirm time
// through the same store calls the Teaching page uses.
func (s *Server) assistantPropose(w http.ResponseWriter, r *http.Request, siteID string, claims *UserClaims, cmd assistant.Command) {
	if claims.Role != "admin" {
		s.writeJSON(w, http.StatusOK, chatReply(cmd,
			"That changes what the system learns or acts on, so only an administrator can propose and confirm it.", nil))
		return
	}
	if s.teaching == nil {
		s.writeJSON(w, http.StatusOK, chatReply(cmd, "Teaching storage is unavailable on this server.", nil))
		return
	}
	params := map[string]interface{}{"subject": cmd.Subject, "target": cmd.Target,
		"action": cmd.Action, "definition": cmd.Definition}
	summary := ""
	switch cmd.Intent {
	case assistant.IntentCreateClass:
		slug := SlugifyTeachingName(cmd.Subject)
		if slug == "" {
			s.writeJSON(w, http.StatusOK, chatReply(cmd,
				"I can create that class, but its name has no Latin letters for the machine slug. "+
					"Create it on the Teaching page where you can set the slug explicitly.", nil))
			return
		}
		params["slug"] = slug
		summary = fmt.Sprintf("Create taught class \"%s\" (slug %s, draft). You then add examples and assign it.", cmd.Subject, slug)
	case assistant.IntentAssignClass:
		classID, zoneID, err := s.resolveClassZone(r, siteID, cmd.Subject, cmd.Target)
		if err != nil {
			s.writeJSON(w, http.StatusOK, chatReply(cmd, err.Error(), nil))
			return
		}
		params["class_id"] = classID
		params["zone_id"] = zoneID
		summary = fmt.Sprintf("Assign class \"%s\" to zone \"%s\" with action %s.", cmd.Subject, cmd.Target, cmd.Action)
	case assistant.IntentRequestRetrain:
		summary = "Request a retrain check. A job opens only when a class reaches the threshold, " +
			"and the candidate must still pass the gold gate before promotion."
	}
	action, err := s.teaching.CreateAssistantAction(r.Context(), ports.AssistantAction{
		SiteID: siteID, ActorID: claims.UserID, Intent: string(cmd.Intent),
		Summary: summary, Params: params, ExpiresAt: time.Now().UTC().Add(assistantActionTTL),
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not store the proposal.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ASSISTANT_ACTION_PROPOSED", action.ID,
		map[string]interface{}{"intent": string(cmd.Intent)})
	reply := chatReply(cmd, summary+" Confirm to apply it; nothing has changed yet.", nil)
	reply["proposed_action"] = map[string]interface{}{
		"id": action.ID, "intent": string(cmd.Intent), "summary": summary,
		"expires_at": action.ExpiresAt.UTC().Format(time.RFC3339),
	}
	s.writeJSON(w, http.StatusOK, reply)
}

func (s *Server) resolveClassZone(r *http.Request, siteID, className, zoneName string) (string, string, error) {
	classes, err := s.teaching.ListTeachingClasses(r.Context(), siteID)
	if err != nil {
		return "", "", errors.New("Could not read taught classes.")
	}
	classID := ""
	for _, c := range classes {
		if strings.EqualFold(c.DisplayName, className) {
			classID = c.ID
		}
		for _, syn := range c.Synonyms {
			if strings.EqualFold(syn, className) {
				classID = c.ID
			}
		}
	}
	if classID == "" {
		return "", "", fmt.Errorf("No taught class named \"%s\" exists in this site.", className)
	}
	if s.floorPlan == nil {
		return "", "", errors.New("Zone data is unavailable on this server.")
	}
	zones, err := s.floorPlan.ListFloorZones(r.Context(), siteID)
	if err != nil {
		return "", "", errors.New("Could not read zones.")
	}
	for _, z := range zones {
		if strings.EqualFold(z.Name, zoneName) {
			return classID, z.ID, nil
		}
	}
	return "", "", fmt.Errorf("No zone named \"%s\" exists in this site.", zoneName)
}

func (s *Server) handleAssistantConfirm(w http.ResponseWriter, r *http.Request, siteID, actionID string) {
	claims := requestClaims(r)
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only an administrator can confirm an assistant action.", nil)
		return
	}
	if s.teaching == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "teaching storage unavailable", nil)
		return
	}
	if _, err := uuid.Parse(actionID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_ID", "The action id is not valid.", nil)
		return
	}
	action, err := s.teaching.ClaimAssistantAction(r.Context(), siteID, actionID, claims.UserID, time.Now().UTC())
	if errors.Is(err, ports.ErrNotFound) {
		s.writeError(w, http.StatusNotFound, "NOT_FOUND",
			"That proposal is missing, expired, already used, or was proposed by someone else.", nil)
		return
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Could not confirm the action.", err)
		return
	}
	str := func(key string) string {
		v, _ := action.Params[key].(string)
		return v
	}
	result := map[string]interface{}{"intent": action.Intent, "executed": true}
	switch assistant.Intent(action.Intent) {
	case assistant.IntentCreateClass:
		created, err := s.teaching.CreateTeachingClass(r.Context(), ports.TeachingClass{
			SiteID: siteID, Slug: str("slug"), DisplayName: str("subject"),
			Kind: ports.TeachingKindObject, Definition: str("definition"),
			Synonyms: []string{}, Status: ports.TeachingStatusDraft, CreatedBy: claims.UserID,
		})
		if errors.Is(err, ports.ErrConflict) {
			result["executed"] = false
			result["answer"] = "A class with that slug already exists; nothing was created."
			break
		}
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not create the class.", err)
			return
		}
		result["answer"] = fmt.Sprintf("Class \"%s\" created as draft. Add examples on the Teaching page, then assign it.", created.DisplayName)
		result["class"] = teachingClassJSON(created)
	case assistant.IntentAssignClass:
		created, err := s.teaching.PutClassAssignment(r.Context(), ports.ClassAssignment{
			SiteID: siteID, ClassID: str("class_id"), TargetKind: ports.AssignTargetZone,
			TargetID: str("zone_id"), Action: str("action"), Severity: "routine",
			Enabled: true, CreatedBy: claims.UserID,
		})
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Could not save the assignment.", err)
			return
		}
		result["answer"] = "Assignment saved."
		result["assignment"] = assignmentJSON(created)
	case assistant.IntentRequestRetrain:
		s.maybeTriggerRetrain(r)
		result["answer"] = "Retrain check requested. A job opens only at the threshold; promotion still needs the gold gate."
	default:
		result["executed"] = false
		result["answer"] = "That proposal is not executable."
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ASSISTANT_ACTION_CONFIRMED", action.ID,
		map[string]interface{}{"intent": action.Intent, "executed": result["executed"]})
	s.writeJSON(w, http.StatusOK, result)
}

func (s *Server) handleAssistantReject(w http.ResponseWriter, r *http.Request, siteID, actionID string) {
	claims := requestClaims(r)
	if claims == nil || claims.UserID == "" {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator required", nil)
		return
	}
	if s.teaching == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "teaching storage unavailable", nil)
		return
	}
	if err := s.teaching.RejectAssistantAction(r.Context(), siteID, actionID, claims.UserID); err != nil {
		if errors.Is(err, ports.ErrNotFound) {
			s.writeError(w, http.StatusNotFound, "NOT_FOUND", "proposal not found", nil)
			return
		}
		s.fail(w, http.StatusInternalServerError, "Could not reject the proposal.", err)
		return
	}
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "ASSISTANT_ACTION_REJECTED", actionID, nil)
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"rejected": true})
}
