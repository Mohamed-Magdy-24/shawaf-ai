package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// A malformed site id must be a clean 400, never reach a database cast that answers 500.
func TestSiteRoutesRejectMalformedSiteID(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, hardeningKey)
	c := claimsOf("access", time.Hour)
	c.Role = "admin"
	tok := signedToken(t, jwt.SigningMethodHS256, c)
	for _, id := range []string{"x%27y", "not-a-uuid", "1%20OR%201=1", "..%2f..%2fetc"} {
		r := httptest.NewRequest("GET", "/api/v1/sites/"+id+"/cameras", nil)
		r.Header.Set("Authorization", "Bearer "+tok)
		w := httptest.NewRecorder()
		s.handleSiteSubRoutes(w, r)
		if w.Code != http.StatusBadRequest && w.Code != http.StatusForbidden && w.Code != http.StatusNotFound && w.Code != http.StatusUnauthorized {
			t.Errorf("%s: want 4xx, got %d", id, w.Code)
		}
		if w.Code >= 500 {
			t.Errorf("%s: server error %d", id, w.Code)
		}
	}
}
