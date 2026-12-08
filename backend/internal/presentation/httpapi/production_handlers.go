package httpapi

import (
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/production"
)

// maxProductionCount bounds one reported count. A line runs at most a few
// hundred cakes a minute, so a window count above this is a broken report,
// not a big day.
const maxProductionCount = 10_000_000

func productionSnapshotJSON(s production.Snapshot) map[string]interface{} {
	mix := s.SKUMix
	if mix == nil {
		mix = map[string]int{}
	}
	perCarton := s.BagsPerCarton
	if perCarton == nil {
		perCarton = map[string]int{}
	}
	return map[string]interface{}{
		"raw_cakes":       s.RawCakes,
		"raw_rejects":     s.RawRejects,
		"bags":            s.Bags,
		"packing_rejects": s.PackingRejects,
		"cartons_sealed":  s.CartonsSealed,
		"sku_mix":         mix,
		"bags_per_carton": perCarton,
	}
}

// productionWindow resolves the summary window: explicit from/to (RFC3339)
// or the last N days (default 1, at most 90), ending now.
func productionWindow(r *http.Request) (from, to time.Time, ok bool) {
	q := r.URL.Query()
	if q.Get("from") != "" || q.Get("to") != "" {
		var err error
		if from, err = time.Parse(time.RFC3339, q.Get("from")); err != nil {
			return from, to, false
		}
		if to, err = time.Parse(time.RFC3339, q.Get("to")); err != nil || !to.After(from) {
			return from, to, false
		}
		return from, to, true
	}
	days := 1
	if v := q.Get("days"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 1 || n > 90 {
			return from, to, false
		}
		days = n
	}
	to = time.Now()
	return to.Add(-time.Duration(days) * 24 * time.Hour), to, true
}

// handleProductionSummary answers GET production/summary for one site: the
// windows' counts folded into one snapshot and reconciled by the same
// engine the worker counting core uses. A not-ok reconciliation is a 200
// with "ok": false and its integrity alerts — the figures are surfaced as
// measured-but-unverified, never dressed up as production truth.
func (s *Server) handleProductionSummary(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	from, to, ok := productionWindow(r)
	if !ok {
		s.writeError(w, http.StatusBadRequest, "INVALID_WINDOW", "Send from/to as RFC3339 with to after from, or days between 1 and 90.", nil)
		return
	}
	base := map[string]interface{}{
		"site_id": siteID,
		"from":    from.UTC().Format(time.RFC3339),
		"to":      to.UTC().Format(time.RFC3339),
	}
	if s.production == nil {
		base["available"] = false
		s.writeJSON(w, http.StatusOK, base)
		return
	}
	rows, tz, err := s.production.ProductionSnapshots(r.Context(), siteID, from, to)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	base["timezone"] = tz
	if len(rows) == 0 {
		base["available"] = false
		s.writeJSON(w, http.StatusOK, base)
		return
	}
	snaps := make([]production.Snapshot, 0, len(rows))
	for _, row := range rows {
		snaps = append(snaps, production.Snapshot{
			RawCakes: row.RawCakes, RawRejects: row.RawRejects, Bags: row.Bags,
			PackingRejects: row.PackingRejects, CartonsSealed: row.CartonsSealed,
			SKUMix: row.SKUMix, BagsPerCarton: row.BagsPerCarton,
		})
	}
	agg := production.Aggregate(snaps)
	result, err := production.DefaultReconciler().Reconcile(agg)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	base["available"] = true
	base["windows"] = len(rows)
	base["snapshot"] = productionSnapshotJSON(agg)
	base["reconciliation"] = result.Figures()
	s.writeJSON(w, http.StatusOK, base)
}

// handleProductionSummaryRoot serves GET /api/v1/production/summary?site_id=
// (the flat contract path) with the caller's site authorization applied.
func (s *Server) handleProductionSummaryRoot(w http.ResponseWriter, r *http.Request) {
	siteID := r.URL.Query().Get("site_id")
	if _, err := uuid.Parse(siteID); err != nil {
		s.writeError(w, http.StatusBadRequest, "INVALID_SITE_ID", "A valid site_id query parameter is required.", nil)
		return
	}
	if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
		return
	}
	s.handleProductionSummary(w, r, siteID)
}

// handleEdgeProductionSnapshot receives one accounting window of line
// counts from the counting core (shared-secret auth). Re-reporting the
// same window replaces it, so retries never double-count.
func (s *Server) handleEdgeProductionSnapshot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.production == nil {
		http.Error(w, `{"error":"production counts unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	var req struct {
		SiteID         string         `json:"site_id"`
		WindowStart    time.Time      `json:"window_start"`
		WindowEnd      time.Time      `json:"window_end"`
		RawCakes       int            `json:"raw_cakes"`
		RawRejects     int            `json:"raw_rejects"`
		Bags           int            `json:"bags"`
		PackingRejects int            `json:"packing_rejects"`
		CartonsSealed  int            `json:"cartons_sealed"`
		SKUMix         map[string]int `json:"sku_mix"`
		BagsPerCarton  map[string]int `json:"bags_per_carton"`
	}
	dec := json.NewDecoder(io.LimitReader(r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !validProductionReport(req.SiteID, req.WindowStart, req.WindowEnd, req.RawCakes, req.RawRejects,
		req.Bags, req.PackingRejects, req.CartonsSealed, req.SKUMix, req.BagsPerCarton) {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !enforceWorkerSiteScope(w, r, req.SiteID) {
		return
	}
	err := s.production.RecordProductionSnapshot(r.Context(), req.SiteID, ports.ProductionCounts{
		WindowStart: req.WindowStart, WindowEnd: req.WindowEnd,
		RawCakes: req.RawCakes, RawRejects: req.RawRejects, Bags: req.Bags,
		PackingRejects: req.PackingRejects, CartonsSealed: req.CartonsSealed,
		SKUMix: req.SKUMix, BagsPerCarton: req.BagsPerCarton,
	})
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	// A re-report replaces the stored window, so ingestion can rewrite up
	// to 31 days of production accounting in one call, under a shared
	// worker token. The audit entry is the only record that it happened.
	s.LogAuditAction(r.Context(), req.SiteID, "edge-worker", "PRODUCTION_SNAPSHOT_INGESTED", req.SiteID, map[string]interface{}{
		"window_start": req.WindowStart.UTC().Format(time.RFC3339), "window_end": req.WindowEnd.UTC().Format(time.RFC3339),
		"raw_cakes": req.RawCakes, "raw_rejects": req.RawRejects, "bags": req.Bags,
		"packing_rejects": req.PackingRejects, "cartons_sealed": req.CartonsSealed,
	})
	s.writeJSON(w, http.StatusOK, map[string]interface{}{"stored": true})
}

func validProductionReport(siteID string, start, end time.Time, rawCakes, rawRejects, bags, packingRejects, cartonsSealed int, skuMix, bagsPerCarton map[string]int) bool {
	if _, err := uuid.Parse(siteID); err != nil {
		return false
	}
	if start.IsZero() || end.IsZero() || !end.After(start) || end.Sub(start) > 31*24*time.Hour {
		return false
	}
	for _, n := range []int{rawCakes, rawRejects, bags, packingRejects, cartonsSealed} {
		if n < 0 || n > maxProductionCount {
			return false
		}
	}
	if len(skuMix) > 128 || len(bagsPerCarton) > 128 {
		return false
	}
	for sku, n := range skuMix {
		if sku == "" || len(sku) > 100 || hasControlChars(sku) || n < 0 || n > maxProductionCount {
			return false
		}
	}
	for sku, n := range bagsPerCarton {
		if sku == "" || len(sku) > 100 || hasControlChars(sku) || n < 1 || n > 100_000 {
			return false
		}
	}
	return true
}
