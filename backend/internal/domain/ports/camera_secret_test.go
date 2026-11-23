package ports

import (
	"strings"
	"testing"
)

func TestScrubQuerySecrets(t *testing.T) {
	result := SanitizeRTSPURL("rtsp://operator:secret@127.0.0.1/live?token=private&channel=1")
	for _, secret := range []string{"operator", "secret", "private"} {
		if strings.Contains(result, secret) {
			t.Fatal("secret leaked")
		}
	}
}
