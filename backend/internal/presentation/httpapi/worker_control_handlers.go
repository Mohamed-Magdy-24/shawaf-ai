package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/network"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"
)

func (s *Server) workerRequest(ctx context.Context, method, path string, payload interface{}) (map[string]interface{}, int) {
	target := strings.TrimRight(os.Getenv("WORKER_CONTROL_URL"), "/")
	token := os.Getenv("WORKER_CONTROL_TOKEN")
	if target == "" || token == "" {
		return map[string]interface{}{"status": "not_started", "error": "Worker control is not configured"}, 503
	}
	var body io.Reader
	if payload != nil {
		b, _ := json.Marshal(payload)
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, target+path, body)
	if err != nil {
		return map[string]interface{}{"status": "not_started", "error": "Invalid worker control configuration"}, 503
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	client := &http.Client{Timeout: 8 * time.Second, CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return map[string]interface{}{"status": "not_started", "error": "Worker is unreachable; camera row was saved but inference was not started"}, 503
	}
	defer resp.Body.Close()
	var out map[string]interface{}
	if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&out) != nil {
		return map[string]interface{}{"status": "not_started", "error": "Invalid worker response"}, 502
	}
	return out, resp.StatusCode
}

// InferenceRunning reports whether the AI worker is actually running a pipeline
// for this camera (authoritative worker runtime, not a stored flag).
func (s *Server) InferenceRunning(site, cameraID string) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	runtime, status := s.workerRequest(ctx, "GET", "/runtime", nil)
	if status != 200 || runtime["site_id"] != site {
		return false
	}
	cams, _ := runtime["cameras"].([]interface{})
	for _, raw := range cams {
		c, ok := raw.(map[string]interface{})
		if ok && c["camera_id"] == cameraID && c["running"] == true {
			return true
		}
	}
	return false
}

// workerLeaseAlive reports whether the relay mapping the worker was given for this camera still
// exists. When it does not (the guard dropped it, or edged restarted), the worker keeps retrying an
// address that can never work again until it is started once more with a fresh one.
func workerLeaseAlive(site, cameraID string) bool {
	workerLeases.Lock()
	defer workerLeases.Unlock()
	l := workerLeases.m[site+"/"+cameraID]
	if l == nil {
		return false
	}
	select {
	case <-l.Done():
		return false
	default:
		return true
	}
}
func (s *Server) startWorkerCamera(ctx context.Context, camera *ports.Camera) map[string]interface{} {
	result, status := s.workerRequest(ctx, "POST", "/cameras/start", map[string]interface{}{"site_id": camera.SiteID, "camera_id": camera.CameraID, "rtsp_url": camera.RTSPURL})
	if status >= 300 {
		result["status"] = "not_started"
	} else {
		go s.syncIdentityToWorkerBounded(camera.SiteID)
	}
	return result
}
func (s *Server) handleWorkerRuntime(w http.ResponseWriter, r *http.Request, site string) {
	if r.Method != "GET" {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	result, status := s.workerRequest(r.Context(), "GET", "/runtime", nil)
	if status == 200 && result["site_id"] != site {
		s.writeError(w, 503, "WORKER_SITE_MISMATCH", "No worker configured for selected site", nil)
		return
	}
	s.writeJSON(w, status, result)
}

var workerLeases = struct {
	sync.Mutex
	m map[string]*rtspguard.Lease
}{m: map[string]*rtspguard.Lease{}}

// Explicit operator action. Inventory registration never starts inference.
func (s *Server) handleCameraInference(w http.ResponseWriter, r *http.Request, site, cameraID string) {
	if r.Method != "POST" {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "POST required", nil)
		return
	}
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || (claims.Role != "admin" && claims.Role != "operator") {
		s.writeError(w, 403, "FORBIDDEN", "Camera management permission required", nil)
		return
	}
	if s.cameraAdmin == nil {
		s.writeError(w, 503, "DATABASE_UNAVAILABLE", "Camera registry unavailable", nil)
		return
	}
	var input struct {
		Action string `json:"action"`
	}
	if json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&input) != nil || (input.Action != "start" && input.Action != "stop") {
		s.writeError(w, 400, "INVALID_ACTION", "Use start or stop", nil)
		return
	}
	if input.Action == "start" {
		result, status, code, msg := s.startInference(r.Context(), site, cameraID)
		if code != "" {
			s.writeError(w, status, code, msg, nil)
			return
		}
		if status < 300 {
			// Remember that this camera should keep running, so a worker restart brings it back.
			_ = s.cameraAdmin.SetInferenceDesired(r.Context(), site, cameraID, true)
		}
		s.writeJSON(w, status, result)
		return
	}
	// An operator stop is final: forget the wish first so the reconciler never restarts it.
	_ = s.cameraAdmin.SetInferenceDesired(r.Context(), site, cameraID, false)
	key := site + "/" + cameraID
	workerLeases.Lock()
	defer workerLeases.Unlock()
	result, status := s.workerRequest(r.Context(), "POST", "/cameras/stop", map[string]interface{}{"site_id": site, "camera_id": cameraID, "rtsp_url": ""})
	if status < 300 {
		if l := workerLeases.m[key]; l != nil {
			delete(workerLeases.m, key)
			l.Release()
		}
	}
	s.writeJSON(w, status, result)
}

// startInference starts one camera on the worker: opens the stored (encrypted) address, checks
// the target, takes the relay lease and sends the start with the drawn zone. The returned code is
// empty on success (the status then comes from the worker). Used by the operator start and by the
// reconciler that restores cameras after a worker restart.
func (s *Server) startInference(ctx context.Context, site, cameraID string) (map[string]interface{}, int, string, string) {
	stream, err := s.cameraAdmin.CameraStreamURL(ctx, site, cameraID)
	if err != nil {
		return nil, 404, "CAMERA_NOT_FOUND", "Camera does not exist in selected site"
	}
	stream, err = crypto.DecryptCameraURL(stream)
	if err != nil {
		return nil, 503, "ENCRYPTION", "Camera credential cannot be opened."
	}
	if network.ValidateCameraTarget(ctx, stream) != nil {
		return nil, 400, "INVALID_TARGET", "Camera target prohibited or unresolved"
	}
	key := site + "/" + cameraID
	workerLeases.Lock()
	defer workerLeases.Unlock()
	if existing := workerLeases.m[key]; existing != nil {
		select {
		case <-existing.Done():
			delete(workerLeases.m, key)
		default:
		}
	}
	var lease *rtspguard.Lease
	if existing := workerLeases.m[key]; existing != nil {
		stream = existing.URL
	} else {
		// Worker start must complete before runtime checks begin.
		startedAt := time.Now()
		lease, err = rtspguard.NewLease(stream, func() bool {
			if time.Since(startedAt) < 10*time.Second {
				return true
			}
			return s.InferenceRunning(site, cameraID)
		}, 30*time.Second)
		if err != nil {
			return nil, 503, "GUARD", "Camera relay busy"
		}
		stream = lease.URL
	}
	startBody := map[string]interface{}{"site_id": site, "camera_id": cameraID, "rtsp_url": stream}
	for k, v := range s.workerZoneFieldsCtx(ctx, site, cameraID) {
		startBody[k] = v
	}
	result, status := s.workerRequest(ctx, "POST", "/cameras/start", startBody)
	if status < 300 {
		go s.syncIdentityToWorkerBounded(site)
	}
	if lease != nil {
		if status >= 300 {
			lease.Release()
		} else {
			workerLeases.m[key] = lease
			go func() {
				<-lease.Done()
				workerLeases.Lock()
				if workerLeases.m[key] == lease {
					delete(workerLeases.m, key)
				}
				workerLeases.Unlock()
			}()
		}
	}
	return result, status, "", ""
}

// handleCameraDetections returns the worker's latest real detections for one camera
// (normalised 0..1 boxes, track ids, zone polygon). Read-only; any signed-in role of the site.
// It never invents data: when inference is not running or has produced no frame yet the
// overlay is null and the reason is stated.
func (s *Server) handleCameraDetections(w http.ResponseWriter, r *http.Request, site, cameraID string) {
	if r.Method != "GET" {
		s.writeError(w, 405, "METHOD_NOT_ALLOWED", "GET required", nil)
		return
	}
	if s.cameraAdmin == nil {
		s.writeError(w, 503, "DATABASE_UNAVAILABLE", "Camera registry unavailable", nil)
		return
	}
	exists, err := s.cameraAdmin.CameraExists(r.Context(), site, cameraID)
	if err != nil || !exists {
		s.writeError(w, 404, "CAMERA_NOT_FOUND", "Camera does not exist in selected site", nil)
		return
	}
	result, status := s.workerRequest(r.Context(), "GET", "/detections?camera_id="+url.QueryEscape(cameraID), nil)
	if status != 200 {
		s.writeJSON(w, 200, map[string]interface{}{"running": false, "overlay": nil, "reason": "worker_unreachable"})
		return
	}
	if result["site_id"] != site {
		s.writeJSON(w, 200, map[string]interface{}{"running": false, "overlay": nil, "reason": "worker_other_site"})
		return
	}
	delete(result, "site_id")
	s.addOverlayNames(r.Context(), site, result)
	s.settleViolatingFlags(r.Context(), site, result)
	if result["overlay"] == nil {
		if result["running"] == true {
			result["reason"] = "no_frame_inferred_yet"
		} else {
			result["reason"] = "inference_not_running"
		}
	}
	s.writeJSON(w, 200, result)
}

// addOverlayNames adds the enrolled employee's name to each detection that carries a face-match
// lead, from this site's directory (active employees only). The worker never sends names.
func (s *Server) addOverlayNames(ctx context.Context, site string, result map[string]interface{}) {
	ov, _ := result["overlay"].(map[string]interface{})
	dets, _ := ov["detections"].([]interface{})
	for _, d := range dets {
		m, _ := d.(map[string]interface{})
		id, _ := m["employee_id"].(string)
		if m == nil || id == "" {
			continue
		}
		name := ""
		if s.employees != nil {
			name = s.employees.ActiveEmployeeName(ctx, site, id)
		}
		if name != "" {
			m["employee_name"] = name
		}
	}
}

// settleViolatingFlags decides which people the live overlay draws as violating. A person the face match
// identified is violating exactly while that employee has a violation no supervisor has closed, on any
// camera, so closing it clears the mark everywhere. Anyone else keeps the worker's own flag: an alert raised
// for their track, or an open incident on their journey. If the lookup fails, identified people are not marked.
func (s *Server) settleViolatingFlags(ctx context.Context, site string, result map[string]interface{}) {
	ov, _ := result["overlay"].(map[string]interface{})
	dets, _ := ov["detections"].([]interface{})
	var open map[string]bool
	loaded := false
	for _, d := range dets {
		m, _ := d.(map[string]interface{})
		if m == nil {
			continue
		}
		id, _ := m["employee_id"].(string)
		if id == "" {
			continue
		}
		if !loaded {
			loaded = true
			if s.violations != nil {
				open, _ = s.violations.OpenViolationPersonIDs(ctx, site)
			}
		}
		m["violating"] = open[id]
	}
}
