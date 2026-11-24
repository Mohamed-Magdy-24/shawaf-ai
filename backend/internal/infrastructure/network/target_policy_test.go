package network

import (
	"context"
	"testing"
)

func TestSharedTargetPolicy(t *testing.T) {
	for _, target := range []string{"rtsp://169.254.169.254/x", "rtsp://metadata.google.internal/x", "rtsp://0.0.0.0/x", "rtsp://224.0.0.1/x", "rtsp://[fe80::1]/x", "rtsp://[fd00::1]/x", "rtsp://[fc00::1]/x", "rtsp://[fdab:1::5]/x", "rtsp://[::ffff:169.254.169.254]/x", "rtsp://[::ffff:0.0.0.0]/x", "rtsp://[ff02::1]/x", "rtsp://cam.example/x", "rtsps://192.168.1.5/x", "http://127.0.0.1/x", "file:///etc/passwd", "rtsp://127.0.0.1/x\r\nfoo"} {
		if ValidateCameraTarget(context.Background(), target) == nil {
			t.Errorf("accepted %q", target)
		}
	}
	for _, target := range []string{"rtsp://127.0.0.1:554/x", "rtsp://192.168.1.50/x"} {
		if err := ValidateCameraTarget(context.Background(), target); err != nil {
			t.Errorf("camera LAN blocked: %v", err)
		}
	}
}
