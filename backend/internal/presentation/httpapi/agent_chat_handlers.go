package httpapi

// Integrated monitoring agent chat (Magdy spec): ask where anyone is, or
// about violations / production / cameras, and get an answer built ONLY
// from stored records. There is deliberately no LLM in this path: intent
// parsing is deterministic keyword matching (English + Egyptian Arabic),
// every fact in an answer carries a citation (record id + timestamp +
// evidence href), and when the data does not support an answer the agent
// says "unknown" instead of guessing. An LLM may later rephrase, but it
// must never be the source of a fact.
//
// Route (wiring in NOTES.md): POST /api/v1/sites/{site}/agent/query
// Body: {"question": "..."}  (max 500 chars)
// Roles: admin = everything; operator = cameras/production/aggregate
// violations/unknown counts, NOT a named person's location or history
// (person location is the most sensitive read in the system).

import (
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type agentCitation struct {
	Kind  string `json:"kind"` // person|violation|camera|production_window|sighting
	ID    string `json:"id"`
	Label string `json:"label"`
	At    string `json:"at,omitempty"` // RFC3339
	Href  string `json:"href,omitempty"`
}

type agentAnswer struct {
	Intent     string          `json:"intent"`
	Answer     string          `json:"answer"`
	Known      bool            `json:"known"` // false = honestly unknown / no data
	AsOf       string          `json:"as_of"`
	WindowFrom string          `json:"window_from,omitempty"`
	WindowTo   string          `json:"window_to,omitempty"`
	Citations  []agentCitation `json:"citations"`
	Suggest    []string        `json:"suggestions,omitempty"`
}

const agentSuggestions = "Try: 'Where is <name>?', 'Violations today', 'Production today', 'Camera status', 'Unknown persons today' (Arabic works too: فين <الاسم>؟ / مخالفات النهاردة / الإنتاج / حالة الكاميرات)."

func agentWindow(q string, now time.Time) (time.Time, time.Time, string) {
	switch {
	case hasAny(q, "yesterday", "امبارح", "أمس"):
		d := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, time.UTC).AddDate(0, 0, -1)
		return d, d.AddDate(0, 0, 1), "yesterday (UTC)"
	case hasAny(q, "last hour", "past hour", "اخر ساعة", "آخر ساعة"):
		return now.Add(-time.Hour), now, "the last hour"
	case hasAny(q, "week", "اسبوع", "أسبوع"):
		return now.AddDate(0, 0, -7), now, "the last 7 days"
	case hasAny(q, "month", "شهر"):
		return now.AddDate(0, -1, 0), now, "the last month"
	case hasAny(q, "today", "النهاردة", "اليوم"):
		d := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, time.UTC)
		return d, now, "today so far (UTC)"
	default:
		return now.Add(-24 * time.Hour), now, "the last 24 hours"
	}
}

func hasAny(q string, subs ...string) bool {
	for _, s := range subs {
		if strings.Contains(q, s) {
			return true
		}
	}
	return false
}

// agentIntent is pure and unit-tested. Order matters: a named-person
// question wins over generic keywords it may also contain.
func agentIntent(q string) string {
	q = strings.ToLower(strings.TrimSpace(q))
	switch {
	case hasAny(q, "unknown person", "unknown people", "unidentified", "شخص مجهول", "مجهولين", "غير معروف"):
		return "unknown_persons"
	case hasAny(q, "where is", "where's", "locate", "last seen", "path of", "track ", "فين", "أين", "مكان", "اخر ظهور", "آخر ظهور", "مسار"):
		return "where_person"
	case hasAny(q, "violation", "مخالفة", "مخالفات"):
		return "violations"
	case hasAny(q, "production", "carton", "bags", "cakes", "إنتاج", "انتاج", "كراتين", "اكياس", "أكياس"):
		return "production"
	case hasAny(q, "camera", "offline", "online", "كاميرا", "كاميرات"):
		return "camera_status"
	default:
		return "unknown"
	}
}

func (s *Server) handleAgentQuery(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "Use POST.", nil)
		return
	}
	claims := requestClaims(r)
	if claims == nil || (claims.Role != "admin" && claims.Role != "operator") {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "The monitoring agent is for admins and operators.", nil)
		return
	}
	var req struct {
		Question string `json:"question"`
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil || len([]rune(strings.TrimSpace(req.Question))) == 0 || len([]rune(req.Question)) > 500 {
		s.writeError(w, http.StatusBadRequest, "INVALID_QUESTION", "Send {\"question\": \"...\"} up to 500 characters.", nil)
		return
	}
	now := time.Now().UTC()
	ans := s.answerAgent(r, siteID, claims, strings.TrimSpace(req.Question), now)
	// Audit the intent, never the raw question (it may name a person).
	s.LogAuditAction(r.Context(), siteID, claims.UserID, "AGENT_QUERY", "agent",
		map[string]interface{}{"intent": ans.Intent, "known": ans.Known, "role": claims.Role})
	s.writeData(w, http.StatusOK, ans)
}

func unknownAnswer(intent, msg string, now time.Time) agentAnswer {
	return agentAnswer{Intent: intent, Answer: msg, Known: false, AsOf: now.Format(time.RFC3339),
		Citations: []agentCitation{}, Suggest: []string{agentSuggestions}}
}

func (s *Server) answerAgent(r *http.Request, siteID string, claims *UserClaims, question string, now time.Time) agentAnswer {
	q := strings.ToLower(question)
	intent := agentIntent(q)
	from, to, label := agentWindow(q, now)
	base := agentAnswer{Intent: intent, AsOf: now.Format(time.RFC3339),
		WindowFrom: from.Format(time.RFC3339), WindowTo: to.Format(time.RFC3339), Citations: []agentCitation{}}
	switch intent {
	case "where_person":
		if claims.Role != "admin" {
			return unknownAnswer(intent, "A named person's location is admin-only. Ask an admin, or ask me about cameras, production, or violation counts.", now)
		}
		return s.agentWhere(r, siteID, q, base, now)
	case "violations":
		return s.agentViolations(r, siteID, claims, q, from, to, label, base, now)
	case "production":
		return s.agentProduction(r, siteID, from, to, label, base, now)
	case "camera_status":
		return s.agentCameras(r, siteID, q, base, now)
	case "unknown_persons":
		return s.agentUnknown(r, siteID, from, to, label, base, now)
	default:
		return unknownAnswer(intent, "I don't know how to answer that from the monitoring data. "+agentSuggestions, now)
	}
}

// resolvePerson matches by exact business id, else unique name substring.
// Zero or several matches are reported, never guessed.
func (s *Server) resolvePerson(r *http.Request, siteID, q string) (ports.Person, []ports.Person, error) {
	if s.personRegistry == nil {
		return ports.Person{}, nil, fmt.Errorf("registry unavailable")
	}
	people, err := s.personRegistry.ListRegistryPersons(r.Context(), siteID)
	if err != nil {
		return ports.Person{}, nil, err
	}
	var matches []ports.Person
	for _, p := range people {
		if p.BusinessID != "" && strings.Contains(q, strings.ToLower(p.BusinessID)) {
			return p, nil, nil
		}
		if p.FullName != "" && strings.Contains(q, strings.ToLower(p.FullName)) {
			matches = append(matches, p)
		}
	}
	if len(matches) == 1 {
		return matches[0], nil, nil
	}
	// First-name-only fallback, still only when unique.
	if len(matches) == 0 {
		for _, p := range people {
			first := strings.ToLower(strings.Fields(p.FullName + " ")[0])
			if len(first) >= 3 && strings.Contains(q, first) {
				matches = append(matches, p)
			}
		}
		if len(matches) == 1 {
			return matches[0], nil, nil
		}
	}
	return ports.Person{}, matches, nil
}

func (s *Server) agentWhere(r *http.Request, siteID, q string, base agentAnswer, now time.Time) agentAnswer {
	p, ambiguous, err := s.resolvePerson(r, siteID, q)
	if err != nil {
		return unknownAnswer(base.Intent, "Unknown: the person registry is unavailable, so I cannot look anyone up.", now)
	}
	if len(ambiguous) > 1 {
		names := []string{}
		for _, a := range ambiguous {
			names = append(names, fmt.Sprintf("%s (id %s)", a.FullName, a.BusinessID))
		}
		return unknownAnswer(base.Intent, "That name matches more than one enrolled person: "+strings.Join(names, ", ")+". Ask again with the person's id.", now)
	}
	if p.ID == "" {
		return unknownAnswer(base.Intent, "Unknown: no enrolled person matches that name/id in this site. They may be unenrolled (see unknown-person alerts) — I will not guess an identity.", now)
	}
	base.Citations = append(base.Citations, agentCitation{Kind: "person", ID: p.ID,
		Label: fmt.Sprintf("%s (id %s)", p.FullName, p.BusinessID),
		Href:  fmt.Sprintf("/api/v1/sites/%s/person-registry/%s", siteID, p.ID)})
	// 1) Designated-tracking sightings: the only true path source.
	if s.personTracking != nil {
		if d, err := s.personTracking.LatestTrackDesignation(r.Context(), siteID, p.ID, ""); err == nil {
			if sightings, err := s.personTracking.ListTrackSightings(r.Context(), siteID, d.ID, 200); err == nil && len(sightings) > 0 {
				last := sightings[len(sightings)-1]
				cam := last.CameraName
				if cam == "" {
					cam = last.CameraID
				}
				var path []string
				for _, sg := range sightings {
					name := sg.CameraName
					if name == "" {
						name = sg.CameraID
					}
					if len(path) == 0 || !strings.HasPrefix(path[len(path)-1], name+" ") {
						path = append(path, fmt.Sprintf("%s %s", name, sg.ObservedAt.UTC().Format("15:04")))
					}
				}
				base.Known = true
				base.Answer = fmt.Sprintf("%s was last seen on camera %s at %s (%s ago). Recorded path: %s. This is the last recorded sighting, not a live position.",
					p.FullName, cam, last.ObservedAt.UTC().Format(time.RFC3339), now.Sub(last.ObservedAt).Round(time.Minute), strings.Join(path, " → "))
				base.Citations = append(base.Citations, agentCitation{Kind: "sighting", ID: d.ID,
					Label: "tracking sighting on " + cam, At: last.ObservedAt.UTC().Format(time.RFC3339),
					Href: fmt.Sprintf("/api/v1/sites/%s/person-registry/%s/track", siteID, p.ID)})
				return base
			}
		}
	}
	// 2) Fallback: latest attributed violation (zone/camera/time), labeled as such.
	if s.violations != nil {
		recs, err := s.violations.ListViolations(r.Context(), siteID, ports.ViolationFilter{PersonID: p.BusinessID})
		if err == nil && len(recs) > 0 {
			sort.Slice(recs, func(i, j int) bool { return recs[i].CreatedAt.After(recs[j].CreatedAt) })
			v := recs[0]
			where := v.CameraName
			if where == "" {
				where = v.CameraID
			}
			if v.ZoneName != "" {
				where += ", zone " + v.ZoneName
			}
			base.Known = true
			base.Answer = fmt.Sprintf("No tracking sightings for %s. Last recorded appearance: %s at %s (%s ago), from a %s violation. Their current location is unknown.",
				p.FullName, where, v.CreatedAt.UTC().Format(time.RFC3339), now.Sub(v.CreatedAt).Round(time.Minute), v.Type)
			base.Citations = append(base.Citations, agentCitation{Kind: "violation", ID: v.ID,
				Label: v.Type + " on " + where, At: v.CreatedAt.UTC().Format(time.RFC3339),
				Href: "/api/v1/violations/" + v.ID + "/snapshot"})
			return base
		}
	}
	base.Answer = fmt.Sprintf("%s is enrolled (id %s), but there are no tracking sightings or attributed violations on record. Their location is unknown. Start designated tracking from their person page to record a path.",
		p.FullName, p.BusinessID)
	return base
}

func inWindow(t, from, to time.Time) bool { return !t.Before(from) && t.Before(to) }

func (s *Server) agentViolations(r *http.Request, siteID string, claims *UserClaims, q string, from, to time.Time, label string, base agentAnswer, now time.Time) agentAnswer {
	if s.violations == nil {
		return unknownAnswer(base.Intent, "Unknown: violation records are unavailable.", now)
	}
	f := ports.ViolationFilter{}
	personName := ""
	if claims.Role == "admin" { // named-person history is admin-only, like location
		if p, amb, err := s.resolvePerson(r, siteID, q); err == nil && len(amb) == 0 && p.ID != "" {
			f.PersonID, personName = p.BusinessID, p.FullName
		}
	}
	recs, err := s.violations.ListViolations(r.Context(), siteID, f)
	if err != nil {
		return unknownAnswer(base.Intent, "Unknown: violation records could not be read.", now)
	}
	var hits []ports.ViolationRecord
	byType := map[string]int{}
	for _, v := range recs {
		if inWindow(v.CreatedAt, from, to) {
			hits = append(hits, v)
			byType[v.Type]++
		}
	}
	sort.Slice(hits, func(i, j int) bool { return hits[i].CreatedAt.After(hits[j].CreatedAt) })
	who := ""
	if personName != "" {
		who = " for " + personName
	}
	base.Known = true
	if len(hits) == 0 {
		base.Answer = fmt.Sprintf("No violations%s recorded in %s.", who, label)
		return base
	}
	var parts []string
	for t, n := range byType {
		parts = append(parts, fmt.Sprintf("%s: %d", t, n))
	}
	sort.Strings(parts)
	base.Answer = fmt.Sprintf("%d violation(s)%s in %s (%s). Newest first below; each citation opens its snapshot evidence.",
		len(hits), who, label, strings.Join(parts, ", "))
	for i, v := range hits {
		if i >= 5 {
			break
		}
		cam := v.CameraName
		if cam == "" {
			cam = v.CameraID
		}
		base.Citations = append(base.Citations, agentCitation{Kind: "violation", ID: v.ID,
			Label: fmt.Sprintf("%s on %s (%s)", v.Type, cam, v.Status),
			At:    v.CreatedAt.UTC().Format(time.RFC3339), Href: "/api/v1/violations/" + v.ID + "/snapshot"})
	}
	return base
}

func (s *Server) agentProduction(r *http.Request, siteID string, from, to time.Time, label string, base agentAnswer, now time.Time) agentAnswer {
	if s.production == nil {
		return unknownAnswer(base.Intent, "Unknown: production counting is not available for this site.", now)
	}
	rows, tz, err := s.production.ProductionSnapshots(r.Context(), siteID, from, to)
	if err != nil {
		return unknownAnswer(base.Intent, "Unknown: production records could not be read.", now)
	}
	if len(rows) == 0 {
		base.Known = true
		base.Answer = fmt.Sprintf("No production windows recorded in %s — the count is unknown, not zero.", label)
		return base
	}
	var raw, bags, cartons, rawRej, packRej int
	for _, row := range rows {
		raw += row.RawCakes
		bags += row.Bags
		cartons += row.CartonsSealed
		rawRej += row.RawRejects
		packRej += row.PackingRejects
	}
	base.Known = true
	base.Answer = fmt.Sprintf("Production in %s (%d recorded window(s), site timezone %s): %d raw cakes (%d rejects), %d bags (%d packing rejects), %d cartons sealed.",
		label, len(rows), tz, raw, rawRej, bags, packRej, cartons)
	base.Citations = append(base.Citations, agentCitation{Kind: "production_window",
		ID:    rows[len(rows)-1].WindowStart.UTC().Format(time.RFC3339),
		Label: "latest production window", At: rows[len(rows)-1].WindowEnd.UTC().Format(time.RFC3339),
		Href: fmt.Sprintf("/api/v1/sites/%s/production/summary", siteID)})
	return base
}

func (s *Server) agentCameras(r *http.Request, siteID, q string, base agentAnswer, now time.Time) agentAnswer {
	if s.cameraAdmin == nil {
		return unknownAnswer(base.Intent, "Unknown: camera records are unavailable.", now)
	}
	rows, err := s.cameraAdmin.ListCameraHealth(r.Context(), siteID)
	if err != nil {
		return unknownAnswer(base.Intent, "Unknown: camera records could not be read.", now)
	}
	if len(rows) == 0 {
		base.Known = true
		base.Answer = "No cameras are registered for this site."
		return base
	}
	online := 0
	var offline []string
	for _, c := range rows {
		named := c.Name != "" && strings.Contains(q, strings.ToLower(c.Name))
		if c.Online {
			online++
		} else {
			offline = append(offline, c.Name+" ("+c.CameraID+")")
		}
		if named || !c.Online {
			at := ""
			if c.LastHeartbeat != nil {
				at = c.LastHeartbeat.UTC().Format(time.RFC3339)
			}
			status := "offline"
			if c.Online {
				status = "online"
			}
			base.Citations = append(base.Citations, agentCitation{Kind: "camera", ID: c.CameraID,
				Label: fmt.Sprintf("%s: %s, last heartbeat %s", c.Name, status, at), At: at,
				Href: fmt.Sprintf("/api/v1/sites/%s/cameras", siteID)})
		}
	}
	base.Known = true
	base.Answer = fmt.Sprintf("%d of %d cameras online.", online, len(rows))
	if len(offline) > 0 {
		base.Answer += " Offline: " + strings.Join(offline, ", ") + "."
	}
	return base
}

func (s *Server) agentUnknown(r *http.Request, siteID string, from, to time.Time, label string, base agentAnswer, now time.Time) agentAnswer {
	if s.violations == nil {
		return unknownAnswer(base.Intent, "Unknown: violation records are unavailable.", now)
	}
	recs, err := s.violations.ListViolations(r.Context(), siteID, ports.ViolationFilter{})
	if err != nil {
		return unknownAnswer(base.Intent, "Unknown: violation records could not be read.", now)
	}
	n := 0
	for _, v := range recs {
		if inWindow(v.CreatedAt, from, to) && (v.PersonID == nil || *v.PersonID == "") {
			n++
			if len(base.Citations) < 5 {
				cam := v.CameraName
				if cam == "" {
					cam = v.CameraID
				}
				base.Citations = append(base.Citations, agentCitation{Kind: "violation", ID: v.ID,
					Label: "unattributed " + v.Type + " on " + cam, At: v.CreatedAt.UTC().Format(time.RFC3339),
					Href: "/api/v1/violations/" + v.ID + "/snapshot"})
			}
		}
	}
	base.Known = true
	base.Answer = fmt.Sprintf("%d unattributed (unknown-person) violation(s) in %s. Unknown people are never auto-accused: enroll them or mark them as a visit from the unknown-alerts queue.", n, label)
	return base
}
