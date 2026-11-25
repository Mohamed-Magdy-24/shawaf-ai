package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
)

func jpegBytes(w, h int, seed uint8) []byte {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.Set(x, y, color.RGBA{uint8(x) ^ seed, uint8(y) + seed, seed, 255})
		}
	}
	var b bytes.Buffer
	_ = jpeg.Encode(&b, img, nil)
	return b.Bytes()
}

func TestEmployeeProfilePhotosAreSealedRoleGatedAndSiteIsolated(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "integration-test-key-0123456789abcdef")
	db := getTestDB(t)
	s := NewServer(db, postgres.NewDBFromPool(db), nil, nil, nil, "test-signing-key-not-a-user-credential")
	site, other := uuid.NewString(), uuid.NewString()
	for _, id := range []string{site, other} {
		if _, err := db.Exec(`INSERT INTO sites(id, code, name, location, timezone) VALUES($1,$2,'emp-test','test','UTC')`, id, "E"+id[:8]); err != nil {
			t.Skipf("cannot create a test site with this DB role: %v", err)
		}
		defer db.Exec(`DELETE FROM sites WHERE id=$1`, id)
	}
	seed := func(q string, args ...interface{}) {
		tx, _ := db.Begin()
		tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
		if _, err := tx.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
		tx.Commit()
	}
	seed(`INSERT INTO employees(site_id, employee_id, full_name, department) VALUES($1,'EMP7','Sam Test','Ops')`, site)
	seed(`INSERT INTO violations(site_id, camera_id, type, person_id) VALUES($1,'camX','RESTRICTED_ZONE','EMP7')`, site)

	call := func(method, path, role, siteID string, body []byte, ctype string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/"+path, bytes.NewReader(body))
		if ctype != "" {
			r.Header.Set("Content-Type", ctype)
		}
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "u-" + role, Role: role, SiteIDs: []string{siteID}}))
		w := httptest.NewRecorder()
		s.handleEmployeeProfile(w, r, siteID, strings.Split(path, "/"))
		return w
	}
	upload := func(role string, files ...[]byte) *httptest.ResponseRecorder {
		var b bytes.Buffer
		mw := multipart.NewWriter(&b)
		for i, f := range files {
			fw, _ := mw.CreateFormFile("photos", "p"+string(rune('a'+i))+".jpg")
			fw.Write(f)
		}
		mw.Close()
		return call("POST", "api/v1/sites/"+site+"/employees/EMP7/photos", role, site, b.Bytes(), mw.FormDataContentType())
	}
	base := "api/v1/sites/" + site + "/employees/EMP7"

	good, tiny := jpegBytes(320, 320, 1), jpegBytes(80, 80, 2)
	if w := upload("operator", good); w.Code != http.StatusForbidden {
		t.Fatalf("operator must not enrol photos: %d", w.Code)
	}
	w := upload("admin", good, tiny, []byte("not an image"))
	var up struct {
		Added   int `json:"added"`
		Results []struct {
			OK     bool   `json:"ok"`
			ID     string `json:"id"`
			Reason string `json:"reason"`
		} `json:"results"`
	}
	json.Unmarshal(w.Body.Bytes(), &up)
	if w.Code != http.StatusCreated || up.Added != 1 || !up.Results[0].OK || up.Results[1].OK || up.Results[2].OK {
		t.Fatalf("validation wrong: %d %s", w.Code, w.Body.String())
	}
	if !strings.Contains(up.Results[1].Reason, "too small") {
		t.Fatalf("reason must say what to fix: %q", up.Results[1].Reason)
	}
	if w := upload("admin", good); w.Code != http.StatusUnprocessableEntity {
		t.Fatalf("duplicate must be refused: %d", w.Code)
	}

	// Stored only as ciphertext.
	var sealed []byte
	tx, _ := db.Begin()
	tx.Exec(`SELECT set_config('app.site_id', $1, true)`, site)
	if err := tx.QueryRow(`SELECT sealed FROM employee_photos WHERE id=$1`, up.Results[0].ID).Scan(&sealed); err != nil {
		t.Fatal(err)
	}
	tx.Commit()
	if bytes.Contains(sealed, good[:64]) || bytes.HasPrefix(sealed, []byte{0xff, 0xd8}) {
		t.Fatal("photo stored in the clear")
	}

	// Admin reads the stored (re-encoded) image back; operator gets none.
	if g := call("GET", base+"/photos/"+up.Results[0].ID, "admin", site, nil, ""); g.Code != 200 || !isSameSizeImage(g.Body.Bytes(), 320, 320) {
		t.Fatalf("admin read failed: %d", g.Code)
	}
	if g := call("GET", base+"/photos/"+up.Results[0].ID, "operator", site, nil, ""); g.Code != http.StatusForbidden {
		t.Fatalf("operator saw a photo: %d", g.Code)
	}

	// Profile: operator sees violations history but no photo handles or audit; admin sees both.
	var prof map[string]interface{}
	json.Unmarshal(call("GET", base, "operator", site, nil, "").Body.Bytes(), &prof)
	if len(prof["violations"].([]interface{})) != 1 || prof["photo_count"].(float64) != 0 || prof["audit"] != nil {
		t.Fatalf("operator view wrong: %v", prof)
	}
	json.Unmarshal(call("GET", base, "admin", site, nil, "").Body.Bytes(), &prof)
	if prof["photo_count"].(float64) != 1 || len(prof["audit"].([]interface{})) < 2 {
		t.Fatalf("admin view wrong: %v", prof)
	}

	// Another site cannot see this employee or open this photo.
	if g := call("GET", "api/v1/sites/"+other+"/employees/EMP7", "admin", other, nil, ""); g.Code != http.StatusNotFound {
		t.Fatalf("employee leaked across sites: %d", g.Code)
	}
	if g := call("GET", "api/v1/sites/"+other+"/employees/EMP7/photos/"+up.Results[0].ID, "admin", other, nil, ""); g.Code != http.StatusNotFound {
		t.Fatalf("photo leaked across sites: %d", g.Code)
	}

	// Delete removes the photo for good.
	if g := call("DELETE", base+"/photos/"+up.Results[0].ID, "operator", site, nil, ""); g.Code != http.StatusForbidden {
		t.Fatalf("operator deleted a photo: %d", g.Code)
	}
	if g := call("DELETE", base+"/photos/"+up.Results[0].ID, "admin", site, nil, ""); g.Code != 200 {
		t.Fatalf("delete failed: %d", g.Code)
	}
	if g := call("GET", base+"/photos/"+up.Results[0].ID, "admin", site, nil, ""); g.Code != http.StatusNotFound {
		t.Fatalf("deleted photo still readable: %d", g.Code)
	}
	if g := call("GET", "api/v1/sites/"+site+"/employees/bad%20id", "admin", site, nil, ""); g.Code != http.StatusBadRequest {
		t.Fatalf("bad id accepted: %d", g.Code)
	}
}

// Stored photos are re-encoded, so bytes differ from the upload; the image must still decode to the same size.
func isSameSizeImage(b []byte, w, h int) bool {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(b))
	return err == nil && cfg.Width == w && cfg.Height == h
}
