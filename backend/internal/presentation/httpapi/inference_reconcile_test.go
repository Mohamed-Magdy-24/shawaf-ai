package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
)

// After the worker restarts it runs nothing. The reconciler must start exactly the cameras the
// operator left on, leave running ones alone and never restart one the operator stopped.
func TestReconcilerRestoresCamerasAfterWorkerRestart(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	t.Setenv("RTSP_GUARD_BIND", "127.0.0.1:0")
	t.Setenv("RTSP_GUARD_ADVERTISE", "127.0.0.1:0")
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	s.SetPorts(repo, nil, nil, nil)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'rec-test','test','UTC')`, site, "R"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	enc, err := crypto.EncryptCameraURL("rtsp://192.168.50.20:554/stream1")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"on-down", "on-up", "off"} {
		tx, _ := db.Begin()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
		if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,$2,$2,$3)`, site, id, enc); err != nil {
			t.Fatal(err)
		}
		tx.Commit()
	}
	ctx := context.Background()
	for id, want := range map[string]bool{"on-down": true, "on-up": true, "off": false} {
		if err := repo.SetInferenceDesired(ctx, site, id, want); err != nil {
			t.Fatal(err)
		}
	}
	var mu sync.Mutex
	var started []string
	runningNow := []interface{}{map[string]interface{}{"camera_id": "on-up", "running": true}}
	worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if r.URL.Path == "/runtime" {
			json.NewEncoder(w).Encode(map[string]interface{}{"site_id": site, "cameras": runningNow})
			return
		}
		var m map[string]interface{}
		json.NewDecoder(r.Body).Decode(&m)
		started = append(started, m["camera_id"].(string))
		json.NewEncoder(w).Encode(map[string]interface{}{"status": "started"})
	}))
	defer worker.Close()
	t.Setenv("WORKER_CONTROL_URL", worker.URL)
	t.Setenv("WORKER_CONTROL_TOKEN", "tok")
	defer func() {
		workerLeases.Lock()
		for k, l := range workerLeases.m {
			l.Release()
			delete(workerLeases.m, k)
		}
		workerLeases.Unlock()
	}()

	// "on-up" is running on the worker with a live relay address, so it must be left alone.
	live, lerr := rtspguard.NewLease("rtsp://192.168.50.20:554/stream1", nil, time.Minute)
	if lerr != nil {
		t.Fatal(lerr)
	}
	workerLeases.Lock()
	workerLeases.m[site+"/on-up"] = live
	workerLeases.Unlock()
	if n := s.reconcileInferenceOnce(ctx); n != 1 {
		t.Fatalf("expected one restart, got %d (started %v)", n, started)
	}
	if len(started) != 1 || started[0] != "on-down" {
		t.Fatalf("only the wanted camera that was not running may start, got %v", started)
	}
	// Worker unreachable: nothing happens and nothing breaks.
	worker.Close()
	if n := s.reconcileInferenceOnce(ctx); n != 0 {
		t.Fatalf("a dead worker cannot restart anything, got %d", n)
	}
}

// The operator's start marks the camera as wanted and the operator's stop clears it, so a stop
// is never undone by the reconciler.
func TestOperatorStartAndStopSetTheWantedFlag(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	t.Setenv("RTSP_GUARD_BIND", "127.0.0.1:0")
	t.Setenv("RTSP_GUARD_ADVERTISE", "127.0.0.1:0")
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	s.SetPorts(repo, nil, nil, nil)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'flag-test','test','UTC')`, site, "F"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	enc, _ := crypto.EncryptCameraURL("rtsp://192.168.50.21:554/stream1")
	tx, _ := db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,'c1','c1',$2)`, site, enc); err != nil {
		t.Fatal(err)
	}
	tx.Commit()
	worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(map[string]interface{}{"status": "ok"})
	}))
	defer worker.Close()
	t.Setenv("WORKER_CONTROL_URL", worker.URL)
	t.Setenv("WORKER_CONTROL_TOKEN", "tok")
	defer func() {
		workerLeases.Lock()
		for k, l := range workerLeases.m {
			l.Release()
			delete(workerLeases.m, k)
		}
		workerLeases.Unlock()
	}()
	act := func(action string) int {
		r := httptest.NewRequest("POST", "/", strings.NewReader(`{"action":"`+action+`"}`))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: "admin"}))
		w := httptest.NewRecorder()
		s.handleCameraInference(w, r, site, "c1")
		return w.Code
	}
	wanted := func() int {
		ids, _ := repo.ListDesiredCameras(context.Background(), site)
		return len(ids)
	}
	if act("start") != 200 || wanted() != 1 {
		t.Fatalf("start must mark the camera wanted (wanted=%d)", wanted())
	}
	if act("stop") != 200 || wanted() != 0 {
		t.Fatalf("stop must clear the flag (wanted=%d)", wanted())
	}
}

// One camera that fails to start must not stop the others from being restored, and it is tried
// again on the next pass (per-camera recovery, not all-or-nothing).
func TestReconcilerIsolatesAFailingCameraAndRetriesIt(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	t.Setenv("RTSP_GUARD_BIND", "127.0.0.1:0")
	t.Setenv("RTSP_GUARD_ADVERTISE", "127.0.0.1:0")
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	s.SetPorts(repo, nil, nil, nil)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'iso-test','test','UTC')`, site, "I"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	enc, _ := crypto.EncryptCameraURL("rtsp://192.168.50.22:554/stream1")
	ctx := context.Background()
	for _, id := range []string{"a-bad", "b-good"} {
		tx, _ := db.Begin()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
		if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,$2,$2,$3)`, site, id, enc); err != nil {
			t.Fatal(err)
		}
		tx.Commit()
		if err := repo.SetInferenceDesired(ctx, site, id, true); err != nil {
			t.Fatal(err)
		}
	}
	var mu sync.Mutex
	running := map[string]bool{}
	badFails := 1
	worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if r.URL.Path == "/runtime" {
			var cams []interface{}
			for id := range running {
				cams = append(cams, map[string]interface{}{"camera_id": id, "running": true})
			}
			json.NewEncoder(w).Encode(map[string]interface{}{"site_id": site, "cameras": cams})
			return
		}
		var m map[string]interface{}
		json.NewDecoder(r.Body).Decode(&m)
		id := m["camera_id"].(string)
		if id == "a-bad" && badFails > 0 {
			badFails--
			w.WriteHeader(http.StatusInternalServerError)
			json.NewEncoder(w).Encode(map[string]interface{}{"error": "camera unreachable"})
			return
		}
		running[id] = true
		json.NewEncoder(w).Encode(map[string]interface{}{"status": "started"})
	}))
	defer worker.Close()
	t.Setenv("WORKER_CONTROL_URL", worker.URL)
	t.Setenv("WORKER_CONTROL_TOKEN", "tok")
	defer func() {
		workerLeases.Lock()
		for k, l := range workerLeases.m {
			l.Release()
			delete(workerLeases.m, k)
		}
		workerLeases.Unlock()
	}()

	if n := s.reconcileInferenceOnce(ctx); n != 1 {
		t.Fatalf("first pass: the good camera must start even though the bad one failed, got %d", n)
	}
	mu.Lock()
	if !running["b-good"] || running["a-bad"] {
		mu.Unlock()
		t.Fatalf("after pass 1 expected only b-good running, got %v", running)
	}
	mu.Unlock()
	if n := s.reconcileInferenceOnce(ctx); n != 1 {
		t.Fatalf("second pass must retry and start the failed camera, got %d", n)
	}
	mu.Lock()
	defer mu.Unlock()
	if !running["a-bad"] || !running["b-good"] {
		t.Fatalf("after pass 2 both must run, got %v", running)
	}
}

// A worker that still reports the camera as running but whose relay address is gone is stuck
// retrying a dead address. The reconciler must start it again with a fresh one.
func TestReconcilerRestartsRunningCameraWhoseRelayAddressIsGone(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	t.Setenv("RTSP_GUARD_BIND", "127.0.0.1:0")
	t.Setenv("RTSP_GUARD_ADVERTISE", "127.0.0.1:0")
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	s.SetPorts(repo, nil, nil, nil)
	site := uuid.NewString()
	if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'dead-lease','test','UTC')`, site, "D"+site[:8]); err != nil {
		t.Skipf("cannot create a test site with this DB role: %v", err)
	}
	defer db.Exec(`DELETE FROM sites WHERE id=$1`, site)
	enc, _ := crypto.EncryptCameraURL("rtsp://192.168.50.23:554/stream1")
	tx, _ := db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	if _, err := tx.Exec(`INSERT INTO cameras(site_id, camera_id, name, rtsp_sub_url) VALUES($1,'c1','c1',$2)`, site, enc); err != nil {
		t.Fatal(err)
	}
	tx.Commit()
	ctx := context.Background()
	if err := repo.SetInferenceDesired(ctx, site, "c1", true); err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	starts := 0
	startCount := func() int { time.Sleep(100 * time.Millisecond); mu.Lock(); defer mu.Unlock(); return starts }
	worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if r.URL.Path == "/runtime" {
			json.NewEncoder(w).Encode(map[string]interface{}{"site_id": site, "cameras": []interface{}{map[string]interface{}{"camera_id": "c1", "running": true}}})
			return
		}
		if r.URL.Path == "/cameras/start" {
			starts++
		}
		json.NewEncoder(w).Encode(map[string]interface{}{"status": "started"})
	}))
	defer worker.Close()
	t.Setenv("WORKER_CONTROL_URL", worker.URL)
	t.Setenv("WORKER_CONTROL_TOKEN", "tok")
	defer func() {
		workerLeases.Lock()
		for k, l := range workerLeases.m {
			l.Release()
			delete(workerLeases.m, k)
		}
		workerLeases.Unlock()
	}()
	if n := s.reconcileInferenceOnce(ctx); n != 1 || startCount() != 1 {
		t.Fatalf("no relay address: the camera must be restarted once, got %d (starts %d)", n, startCount())
	}
	// Fresh address now exists: the next pass leaves it alone.
	if n := s.reconcileInferenceOnce(ctx); n != 0 || startCount() != 1 {
		t.Fatalf("live relay address: no restart expected, got %d (starts %d)", n, startCount())
	}
	// The relay drops it (as after a long disconnect): restarted again.
	workerLeases.Lock()
	workerLeases.m[site+"/c1"].Release()
	workerLeases.Unlock()
	if n := s.reconcileInferenceOnce(ctx); n != 1 || startCount() != 2 {
		t.Fatalf("released relay address: restart expected, got %d (starts %d)", n, startCount())
	}
}
