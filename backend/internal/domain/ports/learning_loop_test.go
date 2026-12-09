package ports

import "testing"

func f64(v float64) *float64 { return &v }

func safetyClass(name string, p, r float64) ClassGateMetric {
	return ClassGateMetric{Class: name, Safety: true, Precision: f64(p), Recall: f64(r)}
}

// safetyTrio builds a complete canonical safety set at one quality level.
func safetyTrio(p, r float64) []ClassGateMetric {
	return []ClassGateMetric{
		safetyClass("person_no_hairnet", p, r),
		safetyClass("person_no_mask", p, r),
		safetyClass("person_smoking", p, r),
	}
}

func TestGateCheckWin(t *testing.T) {
	prod := append(safetyTrio(0.90, 0.80),
		ClassGateMetric{Class: "carton_intact", Precision: f64(0.60), Recall: f64(0.50)})
	cand := []ClassGateMetric{
		safetyClass("person_no_hairnet", 0.90, 0.80),
		safetyClass("person_no_mask", 0.92, 0.80),                         // precision improves, recall holds
		safetyClass("person_smoking", 0.90, 0.83),                         // recall improves, precision holds
		{Class: "carton_intact", Precision: f64(0.50), Recall: f64(0.40)}, // non-safety regression is reported, not fatal
	}
	v := GateCheck(cand, prod, true)
	if !v.Passed {
		t.Fatalf("a candidate beating production on every safety class must pass, got %q", v.Detail)
	}
	for _, c := range v.Classes {
		if c.Class == "carton_intact" && (c.Passed == nil || *c.Passed) {
			t.Fatalf("the regressed non-safety class must carry a false verdict, got %+v", c)
		}
	}
}

func TestGateCheckSafetyRegressionFails(t *testing.T) {
	prod := safetyTrio(0.90, 0.80)
	cand := safetyTrio(0.90, 0.80)
	cand[1] = safetyClass("person_no_mask", 0.99, 0.79) // recall regressed
	v := GateCheck(cand, prod, true)
	if v.Passed {
		t.Fatal("a safety recall regression must fail the gate even when precision improves")
	}
}

func TestGateCheckTieIsNotAWin(t *testing.T) {
	if v := GateCheck(safetyTrio(0.90, 0.80), safetyTrio(0.90, 0.80), true); v.Passed {
		t.Fatal("an identical twin must not pass: a tie is not a win")
	}
}

func TestGateCheckMissingSafetyClassFails(t *testing.T) {
	cand := []ClassGateMetric{
		safetyClass("person_no_mask", 0.95, 0.90),
		safetyClass("person_smoking", 0.95, 0.90),
		// person_no_hairnet omitted entirely
	}
	v := GateCheck(cand, safetyTrio(0.90, 0.80), true)
	if v.Passed {
		t.Fatal("a candidate that never evaluated a safety class must fail the gate")
	}
}

func TestGateCheckSubmittedSafetyFlagIsIgnored(t *testing.T) {
	// A submission that demotes a safety class to informational must
	// still be judged on it.
	cand := safetyTrio(0.95, 0.90)
	for i := range cand {
		cand[i].Safety = false
	}
	cand[0] = ClassGateMetric{Class: "person_no_hairnet", Safety: false, Precision: f64(0.50), Recall: f64(0.50)}
	if v := GateCheck(cand, safetyTrio(0.90, 0.80), true); v.Passed {
		t.Fatal("a demoted safety class must still decide the gate")
	}
}

func TestGateCheckMissingBaselineFails(t *testing.T) {
	prod := []ClassGateMetric{
		safetyClass("person_no_mask", 0.90, 0.80),
		safetyClass("person_smoking", 0.90, 0.80),
		// production never recorded person_no_hairnet
	}
	if v := GateCheck(safetyTrio(0.95, 0.90), prod, true); v.Passed {
		t.Fatal("a safety class with no production baseline must fail the gate")
	}
}

func TestGateCheckIncompleteSafetyMetricsFail(t *testing.T) {
	cand := safetyTrio(0.95, 0.90)
	cand[1] = ClassGateMetric{Class: "person_no_mask", Safety: true, Precision: f64(0.95)}
	if v := GateCheck(cand, safetyTrio(0.90, 0.80), true); v.Passed {
		t.Fatal("a safety class without a recall must fail the gate")
	}
}

func TestGateCheckBootstrap(t *testing.T) {
	v := GateCheck(safetyTrio(0.90, 0.80), nil, false)
	if !v.Passed {
		t.Fatalf("the first model ever must pass a bootstrap evaluation, got %q", v.Detail)
	}
	incomplete := safetyTrio(0.90, 0.80)
	incomplete[2] = ClassGateMetric{Class: "person_smoking", Safety: true, Precision: f64(0.9)}
	if v := GateCheck(incomplete, nil, false); v.Passed {
		t.Fatal("a bootstrap candidate with incomplete safety metrics must fail")
	}
	if v := GateCheck(nil, nil, false); v.Passed {
		t.Fatal("an empty candidate must fail")
	}
}
