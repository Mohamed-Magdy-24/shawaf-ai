package httpapi

import (
	"encoding/csv"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"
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
	isAdmin := false
	var allowedSites map[string]bool
	if claims != nil {
		if claims.Role == "senior_management" || claims.Role == "admin" || claims.Role == "corp_admin" {
			isAdmin = true
		} else {
			allowedSites = make(map[string]bool)
			for _, sid := range claims.SiteIDs {
				allowedSites[sid] = true
			}
		}
	}

	// Fail-closed: operator with zero assigned sites gets ZERO sites
	if claims != nil && !isAdmin && len(allowedSites) == 0 {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data":  []interface{}{},
			"meta":  map[string]interface{}{"total": 0},
			"sites": []interface{}{},
		})
		return
	}

	if s.db == nil {
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data":  []interface{}{},
			"meta":  map[string]interface{}{"total": 0},
			"sites": []interface{}{},
		})
		return
	}

	query := `SELECT id, name, location, code, timezone, is_active FROM sites ORDER BY name`
	rows, err := s.db.QueryContext(r.Context(), query)
	if err != nil {
		// Fallback query if columns are minimal
		rows, err = s.db.QueryContext(r.Context(), `SELECT id, name, location FROM sites ORDER BY name`)
		if err != nil {
			http.Error(w, fmt.Sprintf(`{"error":"%v"}`, err), http.StatusInternalServerError)
			return
		}
		defer rows.Close()

		var sites []map[string]interface{}
		for rows.Next() {
			var id, name, loc string
			if err := rows.Scan(&id, &name, &loc); err == nil {
				if !isAdmin && allowedSites != nil && !allowedSites[id] {
					continue
				}
				code := "BNF"
				if strings.Contains(name, "RNF") {
					code = "RNF"
				}
				sites = append(sites, map[string]interface{}{
					"id":        id,
					"code":      code,
					"name":      name,
					"timezone":  "Africa/Cairo",
					"is_active": true,
				})
			}
		}
		if sites == nil {
			sites = []map[string]interface{}{}
		}
		res := map[string]interface{}{
			"data":  sites,
			"meta":  map[string]interface{}{"total": len(sites)},
			"sites": sites,
		}
		s.writeJSON(w, http.StatusOK, res)
		return
	}
	defer rows.Close()

	var sites []map[string]interface{}
	for rows.Next() {
		var id, name, loc, code, tz string
		var active bool
		if err := rows.Scan(&id, &name, &loc, &code, &tz, &active); err == nil {
			if !isAdmin && allowedSites != nil && !allowedSites[id] {
				continue
			}
			sites = append(sites, map[string]interface{}{
				"id":        id,
				"code":      code,
				"name":      name,
				"timezone":  tz,
				"is_active": active,
			})
		}
	}
	if sites == nil {
		sites = []map[string]interface{}{}
	}
	res := map[string]interface{}{
		"data":  sites,
		"meta":  map[string]interface{}{"total": len(sites)},
		"sites": sites,
	}
	s.writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleZones(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if siteID == "" {
		s.writeError(w, http.StatusBadRequest, "INVALID_ARGUMENT", "site_id parameter required", nil)
		return
	}

	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error(), nil)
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
			s.writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error(), nil)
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
	isGlobal := claims.Role == "senior_management" || claims.Role == "admin" || claims.Role == "corp_admin"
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

// handleExportEmployees streams employee records from the database in CSV format
func (s *Server) handleExportEmployees(w http.ResponseWriter, r *http.Request, siteID string) {
	w.Header().Set("Content-Type", "text/csv; charset=utf-8")
	w.Header().Set("Content-Disposition", fmt.Sprintf(`attachment; filename="employees_%s_%d.csv"`, siteID, time.Now().Unix()))

	writer := csv.NewWriter(w)
	_ = writer.Write([]string{"employee_id", "site_id", "full_name", "department", "source_type", "is_active"})

	if s.db != nil {
		rows, err := s.db.QueryContext(r.Context(), `
			SELECT employee_id, site_id, full_name, department, source_type, is_active
			FROM employees WHERE site_id = $1 ORDER BY employee_id ASC`, siteID)
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var empid, sid, name, dept, stype string
				var active bool
				if err := rows.Scan(&empid, &sid, &name, &dept, &stype, &active); err == nil {
					_ = writer.Write([]string{empid, sid, name, dept, stype, fmt.Sprintf("%t", active)})
				}
			}
		}
	}
	writer.Flush()
}
