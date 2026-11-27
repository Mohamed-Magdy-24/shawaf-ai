package httpapi

import (
	"context"
	"fmt"
	"net/http"
	"sync"
	"time"
)

var (
	healthDbMu     sync.RWMutex
	lastHealthTime time.Time
	lastDbStatus   = "UP"
)

// Version is set at build time: -ldflags "-X github.com/industrial-ai/surveillance/backend/internal/presentation/httpapi.Version=0.2.0".
var Version = "dev"

func (s *Server) handleHealthz(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	healthDbMu.RLock()
	dbStatus := lastDbStatus
	needCheck := time.Since(lastHealthTime) > 1*time.Second
	healthDbMu.RUnlock()

	if needCheck {
		healthDbMu.Lock()
		if time.Since(lastHealthTime) > 1*time.Second {
			if s.audit == nil || s.audit.Ping(context.Background()) != nil {
				lastDbStatus = "DOWN"
			} else {
				lastDbStatus = "UP"
			}
			lastHealthTime = time.Now()
		}
		dbStatus = lastDbStatus
		healthDbMu.Unlock()
	}

	resp := map[string]interface{}{
		"status": "SERVING", "system": "Shawaf AI edged", "version": Version, "uptime_sec": time.Since(s.startTime).Seconds(),
		"components": map[string]string{"postgres": dbStatus},
	}
	s.writeJSON(w, http.StatusOK, resp)
}

// handleMetrics is for the IT admin only; operational counters are not public.
func (s *Server) handleMetrics(w http.ResponseWriter, r *http.Request) {
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.Role != "admin" {
		s.writeError(w, http.StatusForbidden, "FORBIDDEN", "Only the IT admin can read metrics.", nil)
		return
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	uptime := time.Since(s.startTime).Seconds()
	metrics := fmt.Sprintf("# TYPE edged_uptime_seconds gauge\nedged_uptime_seconds %.1f\n# TYPE platform_audit_failures_total counter\nplatform_audit_failures_total %d\n", uptime, s.AuditFailureCount())
	_, _ = w.Write([]byte(metrics))
}
