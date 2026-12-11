package httpapi

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"math"
	"net/http"
	"sort"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

// The edge person-registry sync: how an edge agent receives the site's
// enrolled-person embeddings for its in-memory matcher.
//
// This is the ONLY endpoint that ever opens a sealed embedding
// (crypto.DecryptPersonEmbedding exists for it alone). Operator
// endpoints never call it — enrollment is write-only from the UI. The
// document goes to the site's own edge agents over the worker channel
// (workerAuthMiddleware), the embeddings live in the agent's memory
// only, and persons without an embedding are omitted: there is nothing
// to match them with yet.
//
// Wire encoding of one embedding (the worker's registry parser documents
// the same contract): base64 (standard alphabet) of the vector's
// float32 components in little-endian order, i.e. 4*len(vector) bytes.
// Embeddings are stored sealed as their JSON encoding ([]float64); the
// sync decrypts, narrows to float32 and encodes. A stored value that
// cannot be opened or parsed is skipped, never served raw — one corrupt
// enrollment must not leak ciphertext or wedge the whole sync.
//
// The version is an opaque content hash over the served entries: it
// changes exactly when the served registry changes, and an agent whose
// held version matches skips the document.
func (s *Server) handleEdgePersonRegistry(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personRegistry == nil {
		http.Error(w, `{"error":"person registry unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	siteID := r.URL.Query().Get("site_id")
	if _, err := uuid.Parse(siteID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, siteID) {
		return
	}
	entries, err := s.personRegistry.ListRegistryEmbeddings(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	// Canonical order: the version below hashes the whole document, so
	// every slice in it must be a pure function of registry content,
	// never of store iteration order. Sort by stable ids here rather
	// than trusting each store query's ORDER BY (ties included).
	sort.Slice(entries, func(i, j int) bool { return entries[i].PersonID < entries[j].PersonID })
	persons := make([]interface{}, 0, len(entries))
	for _, e := range entries {
		encoded, ok := encodeRegistryEmbedding(e.EmbeddingEnc)
		if !ok {
			continue
		}
		persons = append(persons, map[string]interface{}{
			"person_id":   e.PersonID,
			"business_id": e.BusinessID,
			"full_name":   e.FullName,
			"role_id":     e.RoleID,
			"embeddings":  []string{encoded},
		})
	}
	// Role rules ride in the same document so identity and rules apply
	// atomically at the edge under one version: a person is never
	// evaluated against a matrix from a different sync than the
	// registry that identified them.
	doc := map[string]interface{}{
		"site_id": siteID,
		"persons": persons,
		"mode":    ports.RoleModeOff,
		"roles":   []interface{}{},
		"rules":   []interface{}{},
		"visits":  []interface{}{},
		"unknown_alerts": map[string]interface{}{
			"severity_by_zone_type": defaultSeverityByZoneType(nil),
		},
	}
	if s.personRoles != nil {
		relay, err := s.personRoles.RoleRelayData(r.Context(), siteID, time.Now().UTC())
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		sort.Slice(relay.Roles, func(i, j int) bool { return relay.Roles[i].ID < relay.Roles[j].ID })
		sort.Slice(relay.Rules, func(i, j int) bool { return relay.Rules[i].ID < relay.Rules[j].ID })
		sort.Slice(relay.Visits, func(i, j int) bool { return relay.Visits[i].ID < relay.Visits[j].ID })
		doc["mode"] = relay.Settings.Mode
		var visitorRoleID interface{}
		if relay.Settings.VisitorRoleID != "" {
			visitorRoleID = relay.Settings.VisitorRoleID
		}
		doc["visitor_role_id"] = visitorRoleID
		roles := make([]interface{}, 0, len(relay.Roles))
		for _, role := range relay.Roles {
			var dwell interface{}
			if role.DwellLimitMin != nil {
				dwell = *role.DwellLimitMin
			}
			roles = append(roles, map[string]interface{}{
				"id": role.ID, "name": role.Name, "is_system": role.IsSystem,
				"default_access":           role.DefaultAccess,
				"default_mask_required":    role.DefaultMaskRequired,
				"default_hairnet_required": role.DefaultHairnetRequired,
				"dwell_limit_min":          dwell,
			})
		}
		doc["roles"] = roles
		rules := make([]interface{}, 0, len(relay.Rules))
		for _, rule := range relay.Rules {
			rules = append(rules, roleRuleJSON(rule))
		}
		doc["rules"] = rules
		visits := make([]interface{}, 0, len(relay.Visits))
		for _, visit := range relay.Visits {
			encoded, ok := encodeRegistryEmbedding(visit.EmbeddingEnc)
			if !ok {
				continue
			}
			allowed := append([]string{}, visit.AllowedZoneIDs...)
			sort.Strings(allowed)
			visits = append(visits, map[string]interface{}{
				"visit_id":         visit.ID,
				"visitor_name":     visit.VisitorName,
				"role_id":          relay.Settings.VisitorRoleID,
				"valid_from":       visit.ValidFrom.UTC().Format(time.RFC3339),
				"valid_until":      visit.ValidUntil.UTC().Format(time.RFC3339),
				"allowed_zone_ids": allowed,
				"embeddings":       []string{encoded},
			})
		}
		doc["visits"] = visits
		doc["unknown_alerts"] = map[string]interface{}{
			"severity_by_zone_type": defaultSeverityByZoneType(&relay.Settings),
		}
	}
	// The version is a hash of the whole document as served (canonical
	// JSON: Go maps marshal with sorted keys), so any change to
	// identity, rules, mode or visits moves it and an agent holding the
	// current version skips the document.
	canonical, err := json.Marshal(doc)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	sum := sha256.Sum256(canonical)
	doc["version"] = hex.EncodeToString(sum[:])
	s.writeJSON(w, http.StatusOK, doc)
}

// encodeRegistryEmbedding opens one sealed embedding and re-encodes it
// for the edge sync wire format documented above. False when the stored
// value cannot be opened or is not a usable vector.
func encodeRegistryEmbedding(sealed string) (string, bool) {
	plain, err := crypto.DecryptPersonEmbedding(sealed)
	if err != nil {
		return "", false
	}
	var dims []float64
	if err := json.Unmarshal([]byte(plain), &dims); err != nil {
		return "", false
	}
	if len(dims) == 0 || len(dims) > maxEmbeddingDims {
		return "", false
	}
	buf := make([]byte, 4*len(dims))
	for i, v := range dims {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return "", false
		}
		binary.LittleEndian.PutUint32(buf[4*i:], math.Float32bits(float32(v)))
	}
	return base64.StdEncoding.EncodeToString(buf), true
}

// defaultSeverityByZoneType resolves the full severity map the edge
// applies to unknown alerts: operator overrides over the spec seeds.
func defaultSeverityByZoneType(settings *ports.SiteRoleSettings) map[string]interface{} {
	out := map[string]interface{}{}
	for _, zoneType := range ports.RoleZoneTypes {
		if settings != nil {
			out[zoneType] = settings.SeverityFor(zoneType)
		} else {
			out[zoneType] = ports.DefaultAlertSeverity(zoneType)
		}
	}
	return out
}
