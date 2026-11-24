package network

import (
	"os"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
)

// Probe tests run against fake servers on loopback. Production keeps loopback blocked.
func TestMain(m *testing.M) {
	AllowLoopbackTargets = true
	rtspguard.AllowLoopbackTargets = true
	os.Exit(m.Run())
}
