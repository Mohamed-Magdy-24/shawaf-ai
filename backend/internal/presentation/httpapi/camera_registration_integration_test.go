package httpapi

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCameraSaveRealDatabaseAndHonestStartFailure(t *testing.T) {

	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-signing-key-not-a-user-credential")
	site := "11111111-1111-1111-1111-111111111111"
	id := "probe-" + uuid.NewString()
	random := make([]byte, 20)
	rand.Read(random)
	secret := hex.EncodeToString(random)
	// Credentials generated per-test, never real camera secrets or hardcoded defaults.
	target := "rtsp://" + secret + ":" + secret + "@127.0.0.1:9/live"
	req := func() *http.Request {
		r := httptest.NewRequest("POST", "/", strings.NewReader(`{"camera_id":"`+id+`","name":"Runtime registration test","rtsp_url":"`+target+`","fps_target":4}`))
		return r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: "operator", SiteIDs: []string{site}}))
	}
	t.Setenv("WORKER_CONTROL_URL", "")
	w := httptest.NewRecorder()
	s.handleRegisterSiteCamera(w, req(), site)
	if w.Code != 201 {
		t.Fatalf("save failed: %d %s", w.Code, w.Body.String())
	}
	var result map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &result)
	if result["inference"].(map[string]interface{})["status"] != "not_started" {
		t.Fatal("unconfigured worker falsely started")
	}
	if strings.Contains(w.Body.String(), secret) {
		t.Fatal("credential leaked in registration response")
	}
	var stored string
	err := repo.WithSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		return tx.QueryRow(`SELECT rtsp_sub_url FROM cameras WHERE site_id=$1 AND camera_id=$2`, site, id).Scan(&stored)
	})
	if err != nil || !strings.HasPrefix(stored, "enc:v1:") || strings.Contains(stored, secret) {
		t.Fatalf("real DB row not persisted: %v", err)
	}
	defer repo.WithSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		_, e := tx.Exec(`DELETE FROM cameras WHERE site_id=$1 AND camera_id=$2`, site, id)
		return e
	})
	// Stored real health enriches inventory and never treats ACTIVE as online.
	if err := repo.UpdateCameraHealth(context.Background(), site, id, true, 4.25, 0); err != nil {
		t.Fatal(err)
	}
	w = httptest.NewRecorder()
	s.handleGetSiteCameras(w, req(), site)
	var listed struct {
		Cameras []map[string]interface{} `json:"cameras"`
	}
	json.Unmarshal(w.Body.Bytes(), &listed)
	found := false
	for _, row := range listed.Cameras {
		if row["camera_id"] == id {
			found = true
			if row["health_status"] != "STREAMING" || row["current_fps"] != 4.25 {
				t.Fatalf("missing actual health: %v", row)
			}
		}
	}
	if !found {
		t.Fatal("saved camera missing")
	}
	repo.WithSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		_, e := tx.Exec(`UPDATE camera_health SET last_heartbeat_at=NOW()-INTERVAL '60 seconds' WHERE site_id=$1 AND camera_id=$2`, site, id)
		return e
	})
	w = httptest.NewRecorder()
	s.handleGetSiteCameras(w, req(), site)
	json.Unmarshal(w.Body.Bytes(), &listed)
	for _, row := range listed.Cameras {
		if row["camera_id"] == id && row["health_status"] != "STALE" {
			t.Fatal("stale heartbeat fabricated online")
		}
	}
	repo.WithSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		_, e := tx.Exec(`DELETE FROM camera_health WHERE site_id=$1 AND camera_id=$2`, site, id)
		return e
	})

	s.cameraPort = nil
	w = httptest.NewRecorder()
	s.handleRegisterSiteCamera(w, req(), site)
	if w.Code != 503 {
		t.Fatal("nil registry fabricated success")
	}
}
