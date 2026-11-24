package crypto

import (
	"strings"
	"testing"
)

func TestCameraCiphertext(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", strings.Repeat("k", 32))
	raw := "rtsp://test-user:test-password@10.10.10.110/live"
	enc, e := EncryptCameraURL(raw)
	if e != nil || strings.Contains(enc, "test-password") || !strings.HasPrefix(enc, CameraPrefix) {
		t.Fatal("not encrypted")
	}
	out, e := DecryptCameraURL(enc)
	if e != nil || out != raw {
		t.Fatal("roundtrip")
	}
	t.Setenv("EDGED_ENCRYPTION_KEY", strings.Repeat("x", 32))
	if _, e = DecryptCameraURL(enc); e == nil {
		t.Fatal("wrong key accepted")
	}
	if _, e = DecryptCameraURL(raw); e == nil {
		t.Fatal("plaintext accepted")
	}
}
