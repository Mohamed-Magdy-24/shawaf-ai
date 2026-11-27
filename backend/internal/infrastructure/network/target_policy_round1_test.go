package network

import (
	"context"
	"testing"
)

// Attack round 1: parser-confusion and internal-service forms that must never be accepted as a camera.
func TestTargetPolicyParserConfusionAndInternalPorts(t *testing.T) {
	prev := AllowLoopbackTargets
	AllowLoopbackTargets = false
	defer func() { AllowLoopbackTargets = prev }()
	bad := []string{
		"rtsp://127.1/x", "rtsp://2130706433/x", "rtsp://0x7f.0.0.1/x", "rtsp://0177.0.0.1/x",
		"rtsp://[::ffff:127.0.0.1]/x", "rtsp://[::ffff:7f00:1]/x", "rtsp://[fe80::1%25eth0]/x", "rtsp://[::]/x",
		"rtsp://user@127.0.0.1@192.168.1.5/x", "rtsp://192.168.1.5@127.0.0.1/x", "rtsp://192.168.1.5:80@127.0.0.1/x",
		"rtsp://192.168.1.5#@127.0.0.1/x", "rtsp://192.168.1.5\\@127.0.0.1/x", "rtsp://192.168.1.5/x\tfoo",
		"rtsp://169.254.169.254:554/latest", "rtsp://[64:ff9b::a9fe:a9fe]/x", "rtsp://[::ffff:a9fe:a9fe]/x",
		"RTSP://LOCALHOST/x", "rtsp://localhost./x", "rtsp://192.168.1.5:5432/x", "rtsp://10.0.0.2:8080/x",
		"rtsp://10.0.0.2:50051/x", "rtsp://10.0.0.2:1984/x", "rtsp://10.0.0.2:22/x", "rtsp://10.0.0.2:0/x", "rtsp://10.0.0.2:99999/x",
	}
	for _, target := range bad {
		if ValidateCameraTarget(context.Background(), target) == nil {
			t.Errorf("accepted %q", target)
		}
	}
	for _, target := range []string{"rtsp://192.168.1.50/x", "rtsp://10.10.10.50:554/x", "rtsp://192.168.1.50:8555/x", "rtsp://admin:p%40ss@192.168.1.50:554/cam/realmonitor?channel=1&subtype=0"} {
		if err := ValidateCameraTarget(context.Background(), target); err != nil {
			t.Errorf("legitimate camera blocked %q: %v", target, err)
		}
	}
}
