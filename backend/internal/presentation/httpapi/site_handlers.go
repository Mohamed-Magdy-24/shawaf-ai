package httpapi

import (
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
)

type sitesCacheEntry struct {
	payload   []byte
	timestamp time.Time
}

var (
	sitesCacheMu sync.RWMutex
	cachedSites  sitesCacheEntry
)

func (s *Server) handleSites(w http.ResponseWriter, r *http.Request) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if r.Method == http.MethodPost {
		s.handleCreateSite(w, r, claims)
		return
	}
	if r.Method != http.MethodGet {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD", "Method not allowed.", nil)
		return
	}
	isAdmin := false
	var allowedSites map[string]bool
	if claims != nil {
		if claims.Role == "admin" {
			isAdmin = true
		} else {
			allowedSites = make(map[string]bool)
			for _, sid := range claims.SiteIDs {
				allowedSites[sid] = true
			}
		}
	}
	sites := []map[string]interface{}{}
	respond := func() {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data":  sites,
			"meta":  map[string]interface{}{"total": len(sites)},
			"sites": sites,
		})
	}

	// Fail-closed: operator with zero assigned sites gets ZERO sites
	if claims != nil && !isAdmin && len(allowedSites) == 0 || s.siteStore == nil {
		respond()
		return
	}

	list, err := s.siteStore.ListSites(r.Context())
	if err != nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Sites are temporarily unavailable.", nil)
		return
	}
	for _, st := range list {
		if !isAdmin && allowedSites != nil && !allowedSites[st.ID] {
			continue
		}
		sites = append(sites, map[string]interface{}{
			"id":        st.ID,
			"code":      st.Code,
			"name":      st.Name,
			"location":  st.Location,
			"timezone":  st.Timezone,
			"is_active": st.IsActive,
		})
	}
	respond()
}

var siteCodePattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,19}$`)

// handleCreateSite lets the IT admin define a factory site. Nothing is seeded:
// every site, code and timezone comes from what the admin enters.
func (s *Server) handleCreateSite(w http.ResponseWriter, r *http.Request, claims *UserClaims) {
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only the IT admin can create sites.", nil)
		return
	}
	if s.siteStore == nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Sites are temporarily unavailable.", nil)
		return
	}
	var in struct {
		Name     string `json:"name"`
		Code     string `json:"code"`
		Location string `json:"location"`
		Timezone string `json:"timezone"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4096)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if d.Decode(&in) != nil {
		s.writeError(w, http.StatusBadRequest, "INPUT", "Invalid site form.", nil)
		return
	}
	in.Name, in.Code, in.Location, in.Timezone = strings.TrimSpace(in.Name), strings.TrimSpace(in.Code), strings.TrimSpace(in.Location), strings.TrimSpace(in.Timezone)
	if in.Name == "" || len(in.Name) > 100 || len(in.Location) > 255 {
		s.writeError(w, http.StatusBadRequest, "INPUT", "Site name is required (max 100 characters).", nil)
		return
	}
	if !siteCodePattern.MatchString(in.Code) {
		s.writeError(w, http.StatusBadRequest, "INPUT", "Site code must be 1-20 letters, digits, dash or underscore.", nil)
		return
	}
	if _, err := time.LoadLocation(in.Timezone); err != nil || in.Timezone == "" || in.Timezone == "Local" {
		s.writeError(w, http.StatusBadRequest, "INPUT", "Timezone must be an IANA name such as Africa/Cairo.", nil)
		return
	}
	if in.Location == "" {
		in.Location = in.Name
	}
	id := uuid.NewString()
	err := s.siteStore.CreateSite(r.Context(), ports.SiteRecord{ID: id, Name: in.Name, Location: in.Location, Code: in.Code, Timezone: in.Timezone})
	if err != nil {
		if errors.Is(err, ports.ErrSiteCodeExists) {
			s.writeError(w, http.StatusConflict, "CONFLICT", "A site with this code already exists.", nil)
			return
		}
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Site could not be saved.", nil)
		return
	}
	s.LogAuditAction(r.Context(), id, claims.UserID, "SITE_CREATED", "sites", map[string]interface{}{"code": in.Code})
	s.writeData(w, http.StatusCreated, map[string]interface{}{
		"id": id, "code": in.Code, "name": in.Name, "location": in.Location,
		"timezone": in.Timezone, "is_active": true,
	})
}

func (s *Server) handleZones(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID == "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_ARGUMENT", "site_id parameter required", nil)
		return
	}

	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}

	// zones is protected by row level security: read it inside a site-scoped transaction.
	zones := []map[string]interface{}{}
	var zrows []ports.ZoneRow
	var err error
	if s.siteStore != nil {
		zrows, err = s.siteStore.ListZones(r.Context(), siteID)
	}
	for _, z := range zrows {
		zones = append(zones, map[string]interface{}{
			"id": z.ID, "site_id": z.SiteID, "camera_id": z.CameraID, "name": z.Name, "zone_type": z.RiskType, "camera_name": z.CameraName,
			"polygon": json.RawMessage(z.PolygonJSON), "is_active": true, "rule": ruleToBody(z.Rule),
		})
	}
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Zones could not be read.", err)
		return
	}
	s.writeDataList(w, http.StatusOK, "zones", zones, map[string]interface{}{"site_id": siteID, "total": len(zones)})
}

// handleSiteDashboardMetrics computes live operational and safety metrics directly from Postgres for a site
func (s *Server) handleSiteDashboardMetrics(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.siteStore == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "Metrics are unavailable", nil)
		return
	}
	counts, err := s.siteStore.SiteMetricCounts(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "Metrics could not be read.", err)
		return
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":     siteID,
		"computed_at": time.Now().UTC().Format(time.RFC3339),
		"metrics":     counts,
	})
}

// handleGlobalDashboardMetrics computes aggregated operational metrics across all accessible sites
func (s *Server) handleGlobalDashboardMetrics(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID != "" && !strings.EqualFold(siteID, "ALL") {
		if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
			return
		}
		s.handleSiteDashboardMetrics(w, r, siteID)
		return
	}

	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "missing user claims", nil)
		return
	}
	if claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "forbidden: site-scoped operator must specify an authorized site_id; ALL/omitted not permitted", nil)
		return
	}
	if s.siteStore == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "Metrics are unavailable", nil)
		return
	}
	ids := s.siteStore.ListActiveSiteIDs(r.Context())
	total := map[string]int{"total_cameras": 0, "online_cameras": 0, "offline_cameras": 0, "events_24h": 0, "active_alerts": 0,
		"acknowledged_alerts": 0, "resolved_alerts": 0, "dismissed_alerts": 0, "critical_fire_alerts": 0, "active_employees": 0}
	for _, id := range ids {
		counts, err := s.siteStore.SiteMetricCounts(r.Context(), id)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "Metrics could not be read.", err)
			return
		}
		for k, v := range counts {
			total[k] += v
		}
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":     "ALL",
		"computed_at": time.Now().UTC().Format(time.RFC3339),
		"metrics":     total,
	})
}

// handleExportEvents streams incident records from the database in CSV format
func (s *Server) handleExportEvents(w http.ResponseWriter, r *http.Request, siteID string) {
	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="events_%s_%d.csv"`, siteID, time.Now().Unix()))

	writer := csv.NewWriter(w)
	_ = writer.Write([]string{"event_id", "site_id", "camera_id", "zone_id", "event_type", "severity", "state", "occurred_at", "dismissed_reason"})

	if s.siteStore != nil {
		// events is protected by row level security: the store reads inside a site-scoped transaction.
		rows, _ := s.siteStore.ExportEventRows(r.Context(), siteID)
		for _, row := range rows {
			_ = writer.Write(row)
		}
	}
	writer.Flush()
}

// handleExportEmployees returns the site's employees as CSV. The employees table is protected by
// row level security, so it is read inside a site-scoped transaction (a plain pool query sees no rows).
func (s *Server) handleExportEmployees(w http.ResponseWriter, r *http.Request, siteID string) {
	var out [][]string
	if s.siteStore != nil {
		var err error
		out, err = s.siteStore.ExportEmployeeRows(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The export could not be generated.", err)
			return
		}
	}

	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="employees_%s_%d.csv"`, siteID, time.Now().Unix()))
	writer := csv.NewWriter(w)
	_ = writer.Write([]string{"employee_id", "site_id", "full_name", "department", "source_type", "is_active"})
	for _, row := range out {
		_ = writer.Write(spreadsheetSafeRow(row))
	}
	writer.Flush()
}
