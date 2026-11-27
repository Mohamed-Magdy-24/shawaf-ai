package httpapi

import (
	"context"
	"encoding/json"
	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
	"github.com/gorilla/websocket"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"github.com/industrial-ai/surveillance/backend/internal/presentation/ws"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestAccountsRealDatabaseSessionInvalidation(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	ctx := context.Background()
	user := "test-" + uuid.NewString()[:8]
	old := uuid.NewString() + uuid.NewString()
	next := uuid.NewString() + uuid.NewString()
	if e := accounts.Create(ctx, postgres.NewDBFromPool(db), user, old); e != nil {
		t.Fatal(e)
	}
	var id string
	if e := db.QueryRow(`SELECT id FROM operators WHERE username=$1`, user).Scan(&id); e != nil {
		t.Fatal(e)
	}
	defer db.Exec(`DELETE FROM operators WHERE id=$1`, id)
	resetLoginLimiter()
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-signing-key-not-a-real-secret-32")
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
	if e := accounts.Reset(ctx, postgres.NewDBFromPool(db), id, next); e != nil {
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
	// A stranger cannot get in while the account is locked, even with the right password.
	stranger := func(password string) int {
		b, _ := json.Marshal(map[string]string{"username": user, "password": password})
		r := httptest.NewRequest("POST", "/login", strings.NewReader(string(b)))
		r.RemoteAddr = "203.0.113.50:4444"
		w := httptest.NewRecorder()
		s.handleLogin(w, r)
		return w.Code
	}
	if stranger(next) != 429 {
		t.Fatal("account lockout failed")
	}
	// The owner, from an address that already signed in, is not locked out by someone else's guessing.
	if login(next).Code != 200 {
		t.Fatal("owner locked out from a known address")
	}
}

func TestLogoutRevokesRetainedRefreshAndLiveAuthorization(t *testing.T) {
	db := getTestDB(t)
	defer db.Close()
	user := "logout-" + uuid.NewString()[:8]
	pw := uuid.NewString() + uuid.NewString()
	if e := accounts.Create(context.Background(), postgres.NewDBFromPool(db), user, pw); e != nil {
		t.Fatal(e)
	}
	defer db.Exec(`DELETE FROM operators WHERE username=$1`, user)
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-logout-signing-key-long-enough")
	body, _ := json.Marshal(map[string]string{"username": user, "password": pw})
	w := httptest.NewRecorder()
	s.handleLogin(w, httptest.NewRequest("POST", "/", strings.NewReader(string(body))))
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
	var auth map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &auth)
	claims := &UserClaims{}
	_, e := jwt.ParseWithClaims(auth["token"].(string), claims, func(*jwt.Token) (interface{}, error) { return s.tokenSigningKey, nil })
	if e != nil {
		t.Fatal(e)
	}
	hub := ws.NewHub()
	go hub.Run()
	s.wsHub = hub
	socketServer := httptest.NewServer(http.HandlerFunc(hub.HandleWS))
	defer socketServer.Close()
	check := func() bool { return s.liveSessionValid(claims, "11111111-1111-1111-1111-111111111111") }
	ticket := hub.CreateCheckedTicket("11111111-1111-1111-1111-111111111111", claims.UserID, check, claims.ExpiresAt.Time)
	conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(socketServer.URL, "http")+"?ticket="+ticket, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	pending := hub.CreateCheckedTicket("11111111-1111-1111-1111-111111111111", claims.UserID, check, claims.ExpiresAt.Time)
	if !s.liveSessionValid(claims, "11111111-1111-1111-1111-111111111111") {
		t.Fatal("fresh session invalid")
	}
	r := httptest.NewRequest("POST", "/", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", claims))
	w = httptest.NewRecorder()
	s.handleLogout(w, r)
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
	conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, _, err = conn.ReadMessage(); err == nil {
		t.Fatal("retained websocket survived logout")
	}
	if _, valid := hub.ConsumeTicket(pending); valid {
		t.Fatal("pending ticket survived logout")
	}
	if s.liveSessionValid(claims, "11111111-1111-1111-1111-111111111111") {
		t.Fatal("logout retained live auth")
	}
	body, _ = json.Marshal(map[string]interface{}{"refresh_token": auth["refresh_token"]})
	w = httptest.NewRecorder()
	s.handleRefreshToken(w, httptest.NewRequest("POST", "/", strings.NewReader(string(body))))
	if w.Code != 401 {
		t.Fatal("retained refresh survives logout")
	}
}
