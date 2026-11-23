package httpapi

import (
	"context"
	"database/sql"
	"encoding/json"
	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestNVRRealDatabaseManualInventory(t *testing.T) {
	db := getTestDB(t)
	repo := postgres.NewDBFromPool(db)
	s := NewServer(db, repo, nil, nil, nil, "test-only-signing-key-not-a-secret")
	s.SetEncryptionKey(uuid.NewString())
	site := "11111111-1111-1111-1111-111111111111"
	id := "nvr-" + uuid.NewString()
	secret := uuid.NewString()
	call := func(body, role string) int {
		r := httptest.NewRequest("POST", "/", strings.NewReader(body))
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: role, SiteIDs: []string{site}}))
		w := httptest.NewRecorder()
		s.handleSiteNVRs(w, r, site)
		if strings.Contains(w.Body.String(), secret) {
			t.Fatal("NVR password leaked")
		}
		return w.Code
	}
	payload, _ := json.Marshal(map[string]interface{}{"nvr_id": id, "name": "Real DB NVR inventory test", "vendor": "DAHUA", "host_ip": "127.0.0.1", "port": 554, "password": secret})
	if code := call(string(payload), "factory_operator"); code != 403 {
		t.Fatalf("role bypass: %d", code)
	}
	if code := call(`{"name":"invalid","host_ip":"127.0.0.1","vendor":"DAHUA","port":99999}`, "security_manager"); code != 400 {
		t.Fatalf("bad port: %d", code)
	}
	if code := call(string(payload), "security_manager"); code != 201 {
		t.Fatalf("save: %d", code)
	}
	defer repo.WithSiteTx(context.Background(), site, func(tx *sql.Tx) error {
		_, e := tx.Exec(`DELETE FROM nvrs WHERE site_id=$1 AND nvr_id=$2`, site, id)
		return e
	})
	nvr, err := repo.GetNVR(context.Background(), site, id)
	if err != nil {
		t.Fatal(err)
	}
	plain, err := crypto.Decrypt(nvr.EncryptedPassword, s.encryptionKey)
	if err != nil || plain != secret {
		t.Fatal("NVR encrypted password did not roundtrip")
	}
	foreign, err := repo.GetNVR(context.Background(), "22222222-2222-2222-2222-222222222222", id)
	if err == nil || foreign != nil {
		t.Fatal("foreign tenant NVR leaked")
	}
}
