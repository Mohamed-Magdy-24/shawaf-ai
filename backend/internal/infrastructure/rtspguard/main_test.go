package rtspguard

import (
	"os"
	"testing"
)

// Fake cameras in these tests listen on loopback; production refuses loopback targets.
func TestMain(m *testing.M) {
	AllowLoopbackTargets = true
	os.Exit(m.Run())
}
