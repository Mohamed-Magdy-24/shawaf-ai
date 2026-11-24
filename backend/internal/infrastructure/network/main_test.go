package network

import (
	"os"
	"testing"
)

// Probe tests run against fake servers on loopback. Production keeps loopback blocked.
func TestMain(m *testing.M) {
	AllowLoopbackTargets = true
	os.Exit(m.Run())
}
