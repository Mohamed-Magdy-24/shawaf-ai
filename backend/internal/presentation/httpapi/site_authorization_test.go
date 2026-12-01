package httpapi

import (
	"context"
	"net/http/httptest"
	"testing"
)

func TestAuthorizeSiteAccessRefusesMalformedSiteIDsEvenForAdmins(t *testing.T) {
	const site = "11111111-1111-1111-1111-111111111111"
	s := &Server{}
	for _, tc := range []struct {
		name, role, target string
		wantErr            bool
	}{
		{"admin with a real site", "admin", site, false},
		{"admin with injection text", "admin", "' OR 1=1--", true},
		{"admin with an empty id", "admin", "", true},
		{"operator on own site", "factory_operator", site, false},
		{"operator on another site", "factory_operator", "22222222-2222-2222-2222-222222222222", true},
	} {
		r := httptest.NewRequest("GET", "/", nil)
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{Role: tc.role, SiteIDs: []string{site}}))
		if err := s.AuthorizeSiteAccess(r, tc.target); (err != nil) != tc.wantErr {
			t.Errorf("%s: err=%v, wantErr=%v", tc.name, err, tc.wantErr)
		}
	}
}
