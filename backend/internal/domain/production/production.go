// Package production is the Go port of the worker counting core
// (ai-workers/worker/counting/reconcile.py). It reconciles the three count
// points of a production line — raw cakes out of fryer/cooling, bags out of
// packing, cartons sealed — plus the reject stream at each stage, against
// the identities those measurements must satisfy:
//
//   - bags in sealed cartons == cartons x bags-per-carton, per SKU;
//   - bags packed <= raw cakes that survived the raw stage;
//   - waste per stage == input - output, and can never be negative.
//
// When the measured numbers violate an identity beyond tolerance, the
// result is not ok and carries integrity alerts with the figures involved.
// Callers must not publish figures from a not-ok result as production
// truth. Alert codes, figures keys, tolerance and the bags-per-carton
// table are the worker's, verbatim, so the API and the worker agree.
package production

import (
	"fmt"
	"math"
	"regexp"
	"sort"
	"strings"
)

// Alert codes (stable strings; dashboards key off these).
const (
	BagsCartonMismatch = "bags_carton_mismatch"
	BagsExceedCakes    = "bags_exceed_cakes"
	NegativeWaste      = "negative_waste"
	SKUMixMismatch     = "sku_mix_mismatch"
	UnknownSKU         = "unknown_sku"
)

// FactoryBagsPerCarton is the factory-confirmed bags-per-carton table,
// keyed by normalised SKU name (Beef 40, Jumbo 100 g 40, Fried Noodles
// 80 g 40, Supermi 48).
var FactoryBagsPerCarton = map[string]int{
	"beef":              40,
	"jumbo":             40,
	"jumbo 100g":        40,
	"fried noodles":     40,
	"fried noodles 80g": 40,
	"supermi":           48,
}

var sizeSuffixPattern = regexp.MustCompile(`(\d)\s+g\b`)

var skuAliases = map[string]string{
	"beef 70g":          "beef",
	"jumbo 100g":        "jumbo 100g",
	"jumbo beef":        "jumbo 100g",
	"jumbo beef 100g":   "jumbo 100g",
	"fried noodles 80g": "fried noodles 80g",
	"mi goreng":         "fried noodles 80g",
	"mi goreng 80g":     "fried noodles 80g",
	"supermi 56g":       "supermi",
}

// NormaliseSKU normalises an operator-facing SKU label to its table key.
func NormaliseSKU(sku string) string {
	key := strings.Join(strings.Fields(strings.ReplaceAll(strings.ToLower(strings.TrimSpace(sku)), "_", " ")), " ")
	key = sizeSuffixPattern.ReplaceAllString(key, "${1}g")
	if alias, ok := skuAliases[key]; ok {
		return alias
	}
	return key
}

// Tolerance is how much measurement slack an identity may have before it
// alerts. The allowed slack for a check is max(AbsCount, RelFraction *
// reference), where the reference is the larger figure in the identity.
type Tolerance struct {
	AbsCount    int
	RelFraction float64
}

// DefaultTolerance mirrors the worker: 2 units or 0.5%.
var DefaultTolerance = Tolerance{AbsCount: 2, RelFraction: 0.005}

// Allows reports whether a discrepancy stays within tolerance of a reference.
func (t Tolerance) Allows(discrepancy, reference float64) bool {
	return math.Abs(discrepancy) <= math.Max(float64(t.AbsCount), t.RelFraction*math.Abs(reference))
}

// Snapshot is the measured counts for one accounting window (e.g. a shift
// or an hour). SKUMix holds cartons sealed per SKU label and should sum to
// CartonsSealed. BagsPerCarton carries optional per-SKU overrides of the
// factory table.
type Snapshot struct {
	RawCakes       int
	RawRejects     int
	Bags           int
	PackingRejects int
	CartonsSealed  int
	SKUMix         map[string]int
	BagsPerCarton  map[string]int
}

// Alert is one broken identity, with the figures that break it.
type Alert struct {
	Code    string
	Message string
	Figures map[string]float64
}

// Result is the outcome of reconciling one snapshot. OK is false whenever
// any identity is broken beyond tolerance; in that case Alerts explains
// why and the figures must be treated as unverified.
type Result struct {
	OK                    bool
	Alerts                []Alert
	CakesAvailable        int  // raw_cakes - raw_rejects: input to packing
	ExpectedBagsInCartons *int // sum(cartons per SKU x per-SKU count); nil when not computable
	UnpackedBags          *int // bags - expected bags in cartons; nil when not computable
	WasteByStage          map[string]int
	WasteTotal            int
}

// Figures returns the result in the worker's wire shape (reconcile.py
// ReconciliationResult.figures()).
func (r Result) Figures() map[string]interface{} {
	alerts := make([]map[string]interface{}, 0, len(r.Alerts))
	for _, a := range r.Alerts {
		alerts = append(alerts, map[string]interface{}{
			"code":    a.Code,
			"message": a.Message,
			"figures": a.Figures,
		})
	}
	var expected, unpacked interface{}
	if r.ExpectedBagsInCartons != nil {
		expected = *r.ExpectedBagsInCartons
	}
	if r.UnpackedBags != nil {
		unpacked = *r.UnpackedBags
	}
	return map[string]interface{}{
		"ok":                       r.OK,
		"cakes_available":          r.CakesAvailable,
		"expected_bags_in_cartons": expected,
		"unpacked_bags":            unpacked,
		"waste_by_stage":           r.WasteByStage,
		"waste_total":              r.WasteTotal,
		"alerts":                   alerts,
	}
}

// Reconciler checks Snapshots against the production identities.
type Reconciler struct {
	table     map[string]int
	Tolerance Tolerance
}

// NewReconciler builds a reconciler on the factory table plus optional
// per-SKU overrides (keys are normalised before use).
func NewReconciler(overrides map[string]int, tolerance Tolerance) *Reconciler {
	table := make(map[string]int, len(FactoryBagsPerCarton)+len(overrides))
	for k, v := range FactoryBagsPerCarton {
		table[k] = v
	}
	for sku, n := range overrides {
		table[NormaliseSKU(sku)] = n
	}
	return &Reconciler{table: table, Tolerance: tolerance}
}

// DefaultReconciler uses the factory table and the default tolerance.
func DefaultReconciler() *Reconciler {
	return NewReconciler(nil, DefaultTolerance)
}

func (rc *Reconciler) perCarton(overrides map[string]int, skuKey string) (int, bool) {
	if n, ok := overrides[skuKey]; ok {
		return n, true
	}
	n, ok := rc.table[skuKey]
	return n, ok
}

// Reconcile checks one snapshot. A negative count is a caller error, not
// an alert, and is returned as an error (the worker raises ValueError).
func (rc *Reconciler) Reconcile(s Snapshot) (Result, error) {
	for _, field := range []struct {
		name  string
		value int
	}{
		{"raw_cakes", s.RawCakes}, {"raw_rejects", s.RawRejects}, {"bags", s.Bags},
		{"packing_rejects", s.PackingRejects}, {"cartons_sealed", s.CartonsSealed},
	} {
		if field.value < 0 {
			return Result{}, fmt.Errorf("%s must be >= 0, got %d", field.name, field.value)
		}
	}
	tol := rc.Tolerance
	var alerts []Alert

	// Stage 1: raw. Waste here is the reject stream itself; the identity
	// that can break is rejects exceeding production.
	cakesAvailable := s.RawCakes - s.RawRejects
	if cakesAvailable < 0 && !tol.Allows(float64(cakesAvailable), float64(s.RawCakes)) {
		alerts = append(alerts, Alert{
			Code:    NegativeWaste,
			Message: fmt.Sprintf("raw stage: rejects exceed cakes produced (%d rejects vs %d cakes)", s.RawRejects, s.RawCakes),
			Figures: map[string]float64{"raw_cakes": float64(s.RawCakes), "raw_rejects": float64(s.RawRejects)},
		})
	}

	// Stage 2: packing. Output is bags + packing rejects; waste is what
	// went in and came out as neither.
	packingWaste := cakesAvailable - s.Bags - s.PackingRejects
	if s.Bags > cakesAvailable && !tol.Allows(float64(s.Bags-cakesAvailable), float64(s.Bags)) {
		alerts = append(alerts, Alert{
			Code:    BagsExceedCakes,
			Message: fmt.Sprintf("packing produced more bags than cakes available (%d bags vs %d cakes after raw rejects)", s.Bags, cakesAvailable),
			Figures: map[string]float64{"bags": float64(s.Bags), "cakes_available": float64(cakesAvailable)},
		})
	}
	if packingWaste < 0 && !tol.Allows(float64(packingWaste), float64(cakesAvailable)) {
		alerts = append(alerts, Alert{
			Code:    NegativeWaste,
			Message: fmt.Sprintf("packing stage: bags + rejects exceed cakes in (waste would be %d)", packingWaste),
			Figures: map[string]float64{"cakes_available": float64(cakesAvailable), "bags": float64(s.Bags), "packing_rejects": float64(s.PackingRejects)},
		})
	}

	// Stage 3: cartoning. Bags sealed into cartons must match the per-SKU
	// expectation.
	var expectedBags, unpackedBags *int
	if s.CartonsSealed > 0 || len(s.SKUMix) > 0 {
		mixTotal := 0
		for _, cartons := range s.SKUMix {
			mixTotal += cartons
		}
		if mixTotal != s.CartonsSealed {
			alerts = append(alerts, Alert{
				Code:    SKUMixMismatch,
				Message: fmt.Sprintf("per-SKU carton counts do not add up to cartons sealed (%d in the mix vs %d sealed)", mixTotal, s.CartonsSealed),
				Figures: map[string]float64{"sku_mix_total": float64(mixTotal), "cartons_sealed": float64(s.CartonsSealed)},
			})
		}
		expected := 0
		var unknown []string
		overrides := make(map[string]int, len(s.BagsPerCarton))
		for k, v := range s.BagsPerCarton {
			overrides[NormaliseSKU(k)] = v
		}
		for sku, cartons := range s.SKUMix {
			per, ok := rc.perCarton(overrides, NormaliseSKU(sku))
			if !ok {
				unknown = append(unknown, sku)
			} else {
				expected += cartons * per
			}
		}
		if len(unknown) > 0 {
			sort.Strings(unknown)
			alerts = append(alerts, Alert{
				Code:    UnknownSKU,
				Message: "no bags-per-carton figure for SKU(s): " + strings.Join(unknown, ", "),
				Figures: map[string]float64{"unknown_skus": float64(len(unknown))},
			})
		} else {
			exp := expected
			unp := s.Bags - expected
			expectedBags, unpackedBags = &exp, &unp
			if !tol.Allows(float64(unp), float64(max(s.Bags, expected))) {
				alerts = append(alerts, Alert{
					Code:    BagsCartonMismatch,
					Message: fmt.Sprintf("bags packed do not match cartons sealed x bags-per-carton (%d bags vs %d expected from %d cartons)", s.Bags, expected, s.CartonsSealed),
					Figures: map[string]float64{"bags": float64(s.Bags), "expected_bags": float64(expected), "discrepancy": float64(unp), "cartons_sealed": float64(s.CartonsSealed)},
				})
			}
		}
	}

	cartoningWaste := 0
	if unpackedBags != nil {
		cartoningWaste = max(*unpackedBags, 0)
	}
	wasteByStage := map[string]int{
		"raw":       s.RawRejects,
		"packing":   s.PackingRejects + max(packingWaste, 0),
		"cartoning": cartoningWaste,
	}
	return Result{
		OK:                    len(alerts) == 0,
		Alerts:                alerts,
		CakesAvailable:        cakesAvailable,
		ExpectedBagsInCartons: expectedBags,
		UnpackedBags:          unpackedBags,
		WasteByStage:          wasteByStage,
		WasteTotal:            wasteByStage["raw"] + wasteByStage["packing"] + wasteByStage["cartoning"],
	}, nil
}

// Aggregate folds several windows' snapshots into one: counts add up, the
// SKU mix adds up per label, and bags-per-carton overrides merge with
// later windows winning per SKU.
func Aggregate(snaps []Snapshot) Snapshot {
	out := Snapshot{SKUMix: map[string]int{}, BagsPerCarton: map[string]int{}}
	for _, s := range snaps {
		out.RawCakes += s.RawCakes
		out.RawRejects += s.RawRejects
		out.Bags += s.Bags
		out.PackingRejects += s.PackingRejects
		out.CartonsSealed += s.CartonsSealed
		for sku, n := range s.SKUMix {
			out.SKUMix[sku] += n
		}
		for sku, n := range s.BagsPerCarton {
			out.BagsPerCarton[sku] = n
		}
	}
	if len(out.SKUMix) == 0 {
		out.SKUMix = nil
	}
	if len(out.BagsPerCarton) == 0 {
		out.BagsPerCarton = nil
	}
	return out
}
