package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAnalyticsPageRequestContract(t *testing.T) {
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	r := httptest.NewRequest(http.MethodGet, "/api/v1/analytics/dashboard?site_id=11111111-1111-1111-1111-111111111111&range=7D", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "operator", Role: "factory_operator", SiteIDs: []string{"11111111-1111-1111-1111-111111111111"}}))
	w := httptest.NewRecorder()
	s.handleAnalyticsDashboard(w, r)
	if w.Code != http.StatusOK {
		t.Fatalf("page request rejected: %d %s", w.Code, w.Body.String())
	}
}
