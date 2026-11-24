package rtspguard

import "testing"

func TestLeaseRefusesLoopbackAndSelfInProduction(t *testing.T) {
	AllowLoopbackTargets = false
	defer func() { AllowLoopbackTargets = true }()
	g, err := New("127.0.0.1:0", "")
	if err != nil {
		t.Fatal(err)
	}
	defer g.Close()
	for _, raw := range []string{"rtsp://127.0.0.1:554/live", "rtsp://[::1]/live", "rtsp://169.254.169.254/live", "rtsp://0.0.0.0/live"} {
		if _, err := g.Lease(raw, nil, 0); err == nil {
			t.Errorf("%s must be refused", raw)
		}
	}
	if _, err := g.Lease("rtsp://10.10.10.110:554/cam/realmonitor?channel=1", nil, 0); err != nil {
		t.Fatalf("a factory LAN camera must be accepted: %v", err)
	}
}
