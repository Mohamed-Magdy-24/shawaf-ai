package httpapi

import (
	"os"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
)

func TestMain(m *testing.M) {
	network.AllowLoopbackTargets = true
	rtspguard.AllowLoopbackTargets = true
	os.Exit(m.Run())
}
