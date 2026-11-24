package httpapi

import (
	"context"
	"encoding/json"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestAccountsRealDatabaseSessionInvalidation(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ctx := context.Background()
	user := "test-" + uuid.NewString()[:8]
	old := uuid.NewString() + uuid.NewString()
	next := uuid.NewString() + uuid.NewString()
	if e := accounts.Create(ctx, db, user, old); e != nil {
		t.Fatal(e)
	}
	var id string
	if e := db.QueryRow(`SELECT id FROM operators WHERE username=$1`, user).Scan(&id); e != nil {
		t.Fatal(e)
	}
	defer db.Exec(`DELETE FROM operators WHERE id=$1`, id)
	s := NewServer(db, nil, nil, nil, nil, "test-signing-key-not-a-real-secret-32")
	call := func(path, body, token string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/"+path, strings.NewReader(body))
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		if path == "login" {
			s.handleLogin(w, r)
		} else if path == "refresh" {
			s.handleRefreshToken(w, r)
		} else {
			s.authMiddleware(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) })(w, r)
		}
		return w
	}
	login := func(password string) *httptest.ResponseRecorder {
		b, _ := json.Marshal(map[string]string{"username": user, "password": password})
		return call("login", string(b), "")
	}
	w := login(old)
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
	var session map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &session)
	if e := accounts.Reset(ctx, db, id, next); e != nil {
		t.Fatal(e)
	}
	if call("api", "", session["token"].(string)).Code != 401 {
		t.Fatal("old access survives reset")
	}
	body, _ := json.Marshal(map[string]interface{}{"refresh_token": session["refresh_token"]})
	if call("refresh", string(body), "").Code != 401 {
		t.Fatal("old refresh survives reset")
	}
	if login(old).Code != 401 || login(next).Code != 200 {
		t.Fatal("password replacement failed")
	}
	// Account lockout cannot be avoided by spoofing forwarding headers.
	for i := 0; i < 5; i++ {
		login(old)
	}
	if login(next).Code != 429 {
		t.Fatal("account lockout failed")
	}
}
