package httpapi

import (
	"database/sql"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/lib/pq"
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
	if claims != nil && !isAdmin && len(allowedSites) == 0 || s.db == nil {
		respond()
		return
	}

	rows, err := s.db.QueryContext(r.Context(), `SELECT id, name, location, code, timezone, is_active FROM sites ORDER BY name`)
	if err != nil {
		s.writeError(w, http.StatusServiceUnavailable, "UNAVAILABLE", "Sites are temporarily unavailable.", nil)
		return
	}
	defer rows.Close()
	for rows.Next() {
		var id, name, loc, code, tz string
		var active bool
		if err := rows.Scan(&id, &name, &loc, &code, &tz, &active); err != nil {
			continue
		}
		if !isAdmin && allowedSites != nil && !allowedSites[id] {
			continue
		}
		sites = append(sites, map[string]interface{}{
			"id":        id,
			"code":      code,
			"name":      name,
			"location":  loc,
			"timezone":  tz,
			"is_active": active,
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
	if s.db == nil {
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
	_, err := s.db.ExecContext(r.Context(),
		`INSERT INTO sites (id, name, location, code, timezone, is_active) VALUES ($1,$2,$3,$4,$5,true)`,
		id, in.Name, in.Location, in.Code, in.Timezone)
	if err != nil {
		var pgErr *pq.Error
		if errors.As(err, &pgErr) && pgErr.Code == "23505" {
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

	query := `SELECT zone_id, site_id, camera_id, name, polygon_geojson, risk_type FROM zones WHERE site_id = $1`
	rows, err := s.db.QueryContext(r.Context(), query, siteID)
	if err != nil {
		s.writeError(w, http.StatusInternalServerError, "INTERNAL_ERROR", fmt.Sprintf("%v", err), nil)
		return
	}
	defer rows.Close()

	var zones []map[string]interface{}
	for rows.Next() {
		var zid, sid, cid, name, poly, risk string
		if err := rows.Scan(&zid, &sid, &cid, &name, &poly, &risk); err == nil {
			zones = append(zones, map[string]interface{}{
				"id":        zid,
				"site_id":   sid,
				"camera_id": cid,
				"name":      name,
				"zone_type": risk,
				"polygon":   json.RawMessage(poly),
				"severity":  "SEV1",
				"is_active": true,
			})
		}
	}
	s.writeDataList(w, http.StatusOK, "zones", zones, map[string]interface{}{"site_id": siteID, "total": len(zones)})
}

// handleSiteDashboardMetrics computes live operational and safety metrics directly from Postgres for a site
func (s *Server) handleSiteDashboardMetrics(w http.ResponseWriter, r *http.Request, siteID string) {
	metrics := map[string]interface{}{
		"total_cameras":        0,
		"online_cameras":       0,
		"offline_cameras":      0,
		"events_24h":           0,
		"active_alerts":        0,
		"acknowledged_alerts":  0,
		"resolved_alerts":      0,
		"dismissed_alerts":     0,
		"critical_fire_alerts": 0,
		"active_employees":     0,
	}

	if s.db != nil {
		var totalCams, onlineCams int
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM cameras WHERE site_id = $1", siteID).Scan(&totalCams)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM camera_health WHERE site_id = $1 AND online = true", siteID).Scan(&onlineCams)
		metrics["total_cameras"] = totalCams
		metrics["online_cameras"] = onlineCams
		metrics["offline_cameras"] = totalCams - onlineCams

		var events24h, activeAlerts, ackAlerts, resAlerts, disAlerts, fireAlerts int
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE site_id = $1 AND occurred_at >= NOW() - INTERVAL '24 hours'", siteID).Scan(&events24h)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE site_id = $1 AND state = 'NEW'", siteID).Scan(&activeAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE site_id = $1 AND state = 'ACKNOWLEDGED'", siteID).Scan(&ackAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE site_id = $1 AND state = 'RESOLVED'", siteID).Scan(&resAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE site_id = $1 AND state = 'DISMISSED'", siteID).Scan(&disAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE site_id = $1 AND severity = 'CRITICAL_FIRE' AND state IN ('NEW', 'ACKNOWLEDGED')", siteID).Scan(&fireAlerts)

		metrics["events_24h"] = events24h
		metrics["active_alerts"] = activeAlerts
		metrics["acknowledged_alerts"] = ackAlerts
		metrics["resolved_alerts"] = resAlerts
		metrics["dismissed_alerts"] = disAlerts
		metrics["critical_fire_alerts"] = fireAlerts

		var emps int
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM employees WHERE site_id = $1 AND is_active = true", siteID).Scan(&emps)
		metrics["active_employees"] = emps
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":     siteID,
		"computed_at": time.Now().UTC().Format(time.RFC3339),
		"metrics":     metrics,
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

	// Omitted or ALL: Only global administrators (senior_management, admin, corp_admin) may request multi-tenant aggregated metrics
	claims, ok := r.Context().Value("user_claims").(*UserClaims)
	if !ok || claims == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "missing user claims", nil)
		return
	}
	isGlobal := claims.Role == "admin"
	if !isGlobal {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "forbidden: site-scoped operator must specify an authorized site_id; ALL/omitted not permitted", nil)
		return
	}

	metrics := map[string]interface{}{
		"total_cameras":        0,
		"online_cameras":       0,
		"offline_cameras":      0,
		"events_24h":           0,
		"active_alerts":        0,
		"acknowledged_alerts":  0,
		"resolved_alerts":      0,
		"dismissed_alerts":     0,
		"critical_fire_alerts": 0,
		"active_employees":     0,
	}

	if s.db != nil {
		var totalCams, onlineCams int
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM cameras").Scan(&totalCams)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM camera_health WHERE online = true").Scan(&onlineCams)
		metrics["total_cameras"] = totalCams
		metrics["online_cameras"] = onlineCams
		metrics["offline_cameras"] = totalCams - onlineCams

		var events24h, activeAlerts, ackAlerts, resAlerts, disAlerts, fireAlerts int
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE occurred_at >= NOW() - INTERVAL '24 hours'").Scan(&events24h)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE state = 'NEW'").Scan(&activeAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE state = 'ACKNOWLEDGED'").Scan(&ackAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE state = 'RESOLVED'").Scan(&resAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE state = 'DISMISSED'").Scan(&disAlerts)
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM events WHERE severity = 'CRITICAL_FIRE' AND state IN ('NEW', 'ACKNOWLEDGED')").Scan(&fireAlerts)

		metrics["events_24h"] = events24h
		metrics["active_alerts"] = activeAlerts
		metrics["acknowledged_alerts"] = ackAlerts
		metrics["resolved_alerts"] = resAlerts
		metrics["dismissed_alerts"] = disAlerts
		metrics["critical_fire_alerts"] = fireAlerts

		var emps int
		_ = s.db.QueryRowContext(r.Context(), "SELECT COUNT(*) FROM employees WHERE is_active = true").Scan(&emps)
		metrics["active_employees"] = emps
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":     "ALL",
		"computed_at": time.Now().UTC().Format(time.RFC3339),
		"metrics":     metrics,
	})
}

// handleExportEvents streams incident records from the database in CSV format
func (s *Server) handleExportEvents(w http.ResponseWriter, r *http.Request, siteID string) {
	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="events_%s_%d.csv"`, siteID, time.Now().Unix()))

	writer := csv.NewWriter(w)
	_ = writer.Write([]string{"event_id", "site_id", "camera_id", "zone_id", "event_type", "severity", "state", "occurred_at", "dismissed_reason"})

	if s.db != nil {
		rows, err := s.db.QueryContext(r.Context(), `
			SELECT event_id, site_id, camera_id, zone_id, event_type, severity, state, occurred_at, COALESCE(dismissed_reason, '')
			FROM events WHERE site_id = $1 ORDER BY occurred_at DESC LIMIT 1000`, siteID)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var eid, sid, cid, zid, etype, sev, st, occ, reason string
				if err := rows.Scan(&eid, &sid, &cid, &zid, &etype, &sev, &st, &occ, &reason); err == nil {
					_ = writer.Write([]string{eid, sid, cid, zid, etype, sev, st, occ, reason})
				}
			}
		}
	}
	writer.Flush()
}

// handleExportEmployees returns the site's employees as CSV. The employees table is protected by
// row level security, so it is read inside a site-scoped transaction (a plain pool query sees no rows).
func (s *Server) handleExportEmployees(w http.ResponseWriter, r *http.Request, siteID string) {
	var out [][]string
	if s.db != nil {
		err := s.withSiteTx(r.Context(), siteID, func(tx *sql.Tx) error {
			rows, err := tx.QueryContext(r.Context(), `
				SELECT employee_id, site_id, full_name, department, source_type, is_active
				FROM employees WHERE site_id = $1 ORDER BY employee_id ASC`, siteID)
			if err != nil {
				return err
			}
			defer rows.Close()
			for rows.Next() {
				var empid, sid, name, dept, stype string
				var active bool
				if err := rows.Scan(&empid, &sid, &name, &dept, &stype, &active); err != nil {
					return err
				}
				out = append(out, []string{empid, sid, name, dept, stype, fmt.Sprintf("%t", active)})
			}
			return rows.Err()
		})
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
