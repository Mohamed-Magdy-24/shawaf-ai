package application

import "testing"

func TestSavedCameraWithoutInferenceNeverRaisesCoverageLost(t *testing.T) {
	w := NewCoverageWatchdog(nil, nil, 15)
	if w.shouldAlert("site", "cam_saved_only") {
		t.Fatal("no probe: cannot establish inference, must stay silent")
	}
	w.SetInferenceProbe(func(site, cam string) bool { return false })
	if w.shouldAlert("site", "cam_saved_only") {
		t.Fatal("inference not running must not raise COVERAGE_LOST")
	}
	w.SetInferenceProbe(func(site, cam string) bool { return site == "site" && cam == "cam_running" })
	if !w.shouldAlert("site", "cam_running") {
		t.Fatal("running inference with a missed heartbeat must alert")
	}
	if w.shouldAlert("site", "cam_other") || w.shouldAlert("other", "cam_running") {
		t.Fatal("probe is per site and camera")
	}
}
