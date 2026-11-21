package httpapi

import (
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
