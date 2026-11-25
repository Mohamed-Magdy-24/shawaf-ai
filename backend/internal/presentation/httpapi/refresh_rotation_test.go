package httpapi

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func rotationSetup(t *testing.T) (*Server, string, func(tok string) *httptest.ResponseRecorder, map[string]interface{}) {
	db := getTestDB(t)
	t.Cleanup(func() { db.Close() })
	user := "rot-" + uuid.NewString()[:8]
	pw := uuid.NewString() + uuid.NewString()
	if e := accounts.Create(context.Background(), postgres.NewDBFromPool(db), user, pw); e != nil {
		t.Fatal(e)
	}
	var id string
	if e := db.QueryRow(`SELECT id FROM operators WHERE username=$1`, user).Scan(&id); e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() {
		db.Exec(`DELETE FROM refresh_tokens WHERE operator_id=$1`, id)
		db.Exec(`DELETE FROM operators WHERE id=$1`, id)
	})
	resetLoginLimiter()
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-rotation-signing-key-long-enough")
	b, _ := json.Marshal(map[string]string{"username": user, "password": pw})
	w := httptest.NewRecorder()
	s.handleLogin(w, httptest.NewRequest("POST", "/", strings.NewReader(string(b))))
	if w.Code != 200 {
		t.Fatalf("login %d", w.Code)
	}
	var auth map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &auth)
	refresh := func(tok string) *httptest.ResponseRecorder {
		body, _ := json.Marshal(map[string]string{"refresh_token": tok})
		rec := httptest.NewRecorder()
		s.handleRefreshToken(rec, httptest.NewRequest("POST", "/", strings.NewReader(string(body))))
		return rec
	}
	return s, id, refresh, auth
}

func TestRefreshTokenRotatesAndRejectsReuse(t *testing.T) {
	_, _, refresh, auth := rotationSetup(t)
	first := auth["refresh_token"].(string)
	rec := refresh(first)
	if rec.Code != 200 {
		t.Fatalf("first refresh %d %s", rec.Code, rec.Body.String())
	}
	var out map[string]interface{}
	json.Unmarshal(rec.Body.Bytes(), &out)
	second, _ := out["refresh_token"].(string)
	if second == "" || second == first {
		t.Fatal("refresh must return a new refresh token")
	}
	// The new token works once.
	if r := refresh(second); r.Code != 200 {
		t.Fatalf("rotated token must work, got %d", r.Code)
	}
}

func TestRefreshReuseEndsTheWholeSession(t *testing.T) {
	_, _, refresh, auth := rotationSetup(t)
	first := auth["refresh_token"].(string)
	var out map[string]interface{}
	rec := refresh(first)
	json.Unmarshal(rec.Body.Bytes(), &out)
	second := out["refresh_token"].(string)
	// Replaying the used first token is theft: 401 and the family dies.
	if r := refresh(first); r.Code != 401 {
		t.Fatalf("reused token must be 401, got %d", r.Code)
	}
	if r := refresh(second); r.Code != 401 {
		t.Fatalf("newer token of the same family must die after reuse, got %d", r.Code)
	}
}

func TestParallelRefreshWithOneTokenSucceedsOnce(t *testing.T) {
	_, _, refresh, auth := rotationSetup(t)
	first := auth["refresh_token"].(string)
	var wg sync.WaitGroup
	var mu sync.Mutex
	ok := 0
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if refresh(first).Code == 200 {
				mu.Lock()
				ok++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if ok != 1 {
		t.Fatalf("exactly one parallel refresh may succeed, got %d", ok)
	}
}

func TestRefreshDeadAfterDisable(t *testing.T) {
	_, id, refresh, auth := rotationSetup(t)
	if _, e := lastTestDB.Exec(`UPDATE operators SET disabled=true WHERE id=$1`, id); e != nil {
		t.Fatal(e)
	}
	if r := refresh(auth["refresh_token"].(string)); r.Code != 401 {
		t.Fatalf("disabled operator refresh must be 401, got %d", r.Code)
	}
}
