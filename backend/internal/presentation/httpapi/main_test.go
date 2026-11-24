package httpapi

import (
	"os"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
)

func TestMain(m *testing.M) {
	network.AllowLoopbackTargets = true
	os.Exit(m.Run())
}
