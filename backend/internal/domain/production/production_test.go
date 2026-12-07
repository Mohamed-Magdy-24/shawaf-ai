package production

import (
	"testing"
)

// Ported from ai-workers/worker/counting/tests/test_reconcile.py so the Go
// engine is pinned to the worker's behaviour case for case.

func codes(r Result) []string {
	out := []string{}
	for _, a := range r.Alerts {
		out = append(out, a.Code)
	}
	return out
}

func hasCode(r Result, code string) bool {
	for _, c := range codes(r) {
		if c == code {
			return true
		}
	}
	return false
}

func TestHappyPathSingleSKU(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 960, PackingRejects: 20,
		CartonsSealed: 24, SKUMix: map[string]int{"Beef": 24},
	})
	if err != nil {
		t.Fatal(err)
	}
	if !r.OK || len(r.Alerts) != 0 {
		t.Fatalf("want ok with no alerts, got %+v", r)
	}
	if r.CakesAvailable != 980 || *r.ExpectedBagsInCartons != 960 || *r.UnpackedBags != 0 {
		t.Fatalf("figures wrong: %+v", r)
	}
	want := map[string]int{"raw": 20, "packing": 20, "cartoning": 0}
	for k, v := range want {
		if r.WasteByStage[k] != v {
			t.Fatalf("waste_by_stage[%s] = %d, want %d", k, r.WasteByStage[k], v)
		}
	}
	if r.WasteTotal != 40 {
		t.Fatalf("waste_total = %d, want 40", r.WasteTotal)
	}
}

func TestToleranceBreachRaisesBagsCartonAlert(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 900, PackingRejects: 20,
		CartonsSealed: 24, SKUMix: map[string]int{"Beef": 24},
	})
	if err != nil {
		t.Fatal(err)
	}
	if r.OK || !hasCode(r, BagsCartonMismatch) {
		t.Fatalf("want bags_carton_mismatch, got %+v", r)
	}
	for _, a := range r.Alerts {
		if a.Code == BagsCartonMismatch {
			if a.Figures["expected_bags"] != 960 || a.Figures["discrepancy"] != -60 {
				t.Fatalf("alert figures wrong: %v", a.Figures)
			}
		}
	}
}

func TestSmallDiscrepancyWithinToleranceIsOK(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 957, PackingRejects: 20,
		CartonsSealed: 24, SKUMix: map[string]int{"Beef": 24},
	})
	if err != nil {
		t.Fatal(err)
	}
	if !r.OK {
		t.Fatalf("3 bags short must be within tolerance, got %+v", r.Alerts)
	}
}

func TestNegativeWasteAlert(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 990, PackingRejects: 0, CartonsSealed: 0,
	})
	if err != nil {
		t.Fatal(err)
	}
	if r.OK || !hasCode(r, NegativeWaste) || !hasCode(r, BagsExceedCakes) {
		t.Fatalf("want negative_waste + bags_exceed_cakes, got %+v", r)
	}
}

func TestRawRejectsExceedingProductionAlert(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 100, RawRejects: 130, Bags: 0, PackingRejects: 0, CartonsSealed: 0,
	})
	if err != nil {
		t.Fatal(err)
	}
	if r.OK || !hasCode(r, NegativeWaste) {
		t.Fatalf("want negative_waste, got %+v", r)
	}
}

func TestPerSKUMix(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 920, RawRejects: 20, Bags: 880, PackingRejects: 20,
		CartonsSealed: 20, SKUMix: map[string]int{"Beef": 10, "Supermi": 10},
	})
	if err != nil {
		t.Fatal(err)
	}
	if !r.OK || *r.ExpectedBagsInCartons != 880 {
		t.Fatalf("want ok, expected 880, got %+v", r)
	}
}

func TestFactoryTableValues(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 500, RawRejects: 0, Bags: 480, PackingRejects: 20,
		CartonsSealed: 12, SKUMix: map[string]int{"Jumbo 100 g": 6, "Fried Noodles 80 g": 6},
	})
	if err != nil {
		t.Fatal(err)
	}
	if !r.OK || *r.ExpectedBagsInCartons != 480 {
		t.Fatalf("want ok, expected 480, got %+v", r)
	}
}

func TestSKUMixNotSummingToCartonsSealedAlerts(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 800, PackingRejects: 20,
		CartonsSealed: 21, SKUMix: map[string]int{"Beef": 20},
	})
	if err != nil {
		t.Fatal(err)
	}
	if r.OK || !hasCode(r, SKUMixMismatch) {
		t.Fatalf("want sku_mix_mismatch, got %+v", r)
	}
}

func TestUnknownSKUAlertsInsteadOfGuessing(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 800, PackingRejects: 20,
		CartonsSealed: 20, SKUMix: map[string]int{"Mystery Flavor": 20},
	})
	if err != nil {
		t.Fatal(err)
	}
	if r.OK || !hasCode(r, UnknownSKU) || r.ExpectedBagsInCartons != nil {
		t.Fatalf("want unknown_sku and nil expectation, got %+v", r)
	}
}

func TestSpacedSizeLabelsResolve(t *testing.T) {
	for in, want := range map[string]string{
		"Beef 70 g": "beef", "Supermi 56 g": "supermi",
		"Jumbo 100 g": "jumbo 100g", "Fried Noodles 80 g": "fried noodles 80g",
	} {
		if got := NormaliseSKU(in); got != want {
			t.Fatalf("NormaliseSKU(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestSpacedLabelsDoNotRaiseUnknownSKU(t *testing.T) {
	r, err := DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 1000, RawRejects: 20, Bags: 960, PackingRejects: 20,
		CartonsSealed: 24, SKUMix: map[string]int{"Beef 70 g": 24},
	})
	if err != nil {
		t.Fatal(err)
	}
	if hasCode(r, UnknownSKU) || !r.OK || *r.ExpectedBagsInCartons != 960 {
		t.Fatalf("Beef 70 g must resolve to 40/carton, got %+v", r)
	}
	r, err = DefaultReconciler().Reconcile(Snapshot{
		RawCakes: 520, RawRejects: 20, Bags: 480, PackingRejects: 20,
		CartonsSealed: 10, SKUMix: map[string]int{"Supermi 56 g": 10},
	})
	if err != nil {
		t.Fatal(err)
	}
	if hasCode(r, UnknownSKU) || !r.OK || *r.ExpectedBagsInCartons != 480 {
		t.Fatalf("Supermi 56 g must resolve to 48/carton, got %+v", r)
	}
}

func TestNegativeInputsRejected(t *testing.T) {
	if _, err := DefaultReconciler().Reconcile(Snapshot{RawCakes: -1}); err == nil {
		t.Fatal("negative raw_cakes must be an error")
	}
}

func TestAggregateFoldsWindows(t *testing.T) {
	agg := Aggregate([]Snapshot{
		{RawCakes: 500, RawRejects: 10, Bags: 470, PackingRejects: 20, CartonsSealed: 12, SKUMix: map[string]int{"Beef": 12}},
		{RawCakes: 500, RawRejects: 10, Bags: 490, PackingRejects: 0, CartonsSealed: 12, SKUMix: map[string]int{"Beef": 12}},
	})
	if agg.RawCakes != 1000 || agg.Bags != 960 || agg.CartonsSealed != 24 || agg.SKUMix["Beef"] != 24 {
		t.Fatalf("aggregate wrong: %+v", agg)
	}
	r, err := DefaultReconciler().Reconcile(agg)
	if err != nil || !r.OK {
		t.Fatalf("folded windows must reconcile like one snapshot: %+v %v", r, err)
	}
}
