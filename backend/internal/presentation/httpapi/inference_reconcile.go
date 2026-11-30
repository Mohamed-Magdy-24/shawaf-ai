package httpapi

import (
	"context"
	"log"
	"time"
)

// StartInferenceReconciler brings back cameras the operator left running after the AI worker
// restarted (crash, update, reboot). It only restarts cameras marked as wanted, so a camera the
// operator stopped stays stopped. It does nothing while the worker is unreachable and tries again
// on the next tick.
func (s *Server) StartInferenceReconciler(ctx context.Context, every time.Duration) {
	go func() {
		t := time.NewTicker(every)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				s.reconcileInferenceOnce(ctx)
			}
		}
	}()
}

func (s *Server) reconcileInferenceOnce(ctx context.Context) int {
	if s.cameraAdmin == nil {
		return 0
	}
	restarted := 0
	for _, site := range s.getActiveSiteIDs(ctx) {
		wanted, err := s.cameraAdmin.ListDesiredCameras(ctx, site)
		if err != nil || len(wanted) == 0 {
			continue
		}
		callCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
		runtime, status := s.workerRequest(callCtx, "GET", "/runtime", nil)
		cancel()
		if status != 200 {
			continue
		}
		if bound, _ := runtime["site_id"].(string); bound != "" && bound != site {
			continue
		}
		running := map[string]bool{}
		cams, _ := runtime["cameras"].([]interface{})
		for _, raw := range cams {
			if c, ok := raw.(map[string]interface{}); ok && c["running"] == true {
				id, _ := c["camera_id"].(string)
				running[id] = true
			}
		}
		for _, id := range wanted {
			// A camera counts as healthy only if it runs AND its relay address is still valid.
			if running[id] && workerLeaseAlive(site, id) {
				continue
			}
			startCtx, stop := context.WithTimeout(ctx, 20*time.Second)
			_, st, code, _ := s.startInference(startCtx, site, id)
			stop()
			if code == "" && st < 300 {
				restarted++
				log.Printf("[Reconcile] restarted inference for camera %s (worker had it running: %v)", id, running[id])
			} else {
				log.Printf("[Reconcile] could not restart camera %s (status %d %s)", id, st, code)
			}
		}
	}
	return restarted
}
