package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

func requestAs(role, method, target string) *http.Request {
	r := httptest.NewRequest(method, target, nil)
	return r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "u", Role: role}))
}

func TestAuditAndSecurityEndpointsAreAdminOnlyAndReadOnly(t *testing.T) {
	s := &Server{}
	for name, h := range map[string]http.HandlerFunc{"audit": s.handleAuditList, "security": s.handleSecuritySummary} {
		for _, tc := range []struct {
			role, method string
			want         int
		}{
			{"factory_operator", http.MethodGet, http.StatusForbidden},
			{"viewer", http.MethodGet, http.StatusForbidden},
			{"admin", http.MethodPost, http.StatusMethodNotAllowed},
			{"admin", http.MethodDelete, http.StatusMethodNotAllowed},
			{"admin", http.MethodGet, http.StatusServiceUnavailable}, // no store wired in this unit test
		} {
			w := httptest.NewRecorder()
			h(w, requestAs(tc.role, tc.method, "/x"))
			if w.Code != tc.want {
				t.Errorf("%s as %s %s: got %d, want %d", name, tc.role, tc.method, w.Code, tc.want)
			}
		}
	}
}

func TestAuditListRejectsBadFilters(t *testing.T) {
	s := &Server{auditReader: noAuditReader{}}
	for _, q := range []string{"?limit=0", "?limit=9999", "?limit=abc", "?before_id=-1", "?site_id=not-a-uuid"} {
		w := httptest.NewRecorder()
		s.handleAuditList(w, requestAs("admin", http.MethodGet, "/api/v1/audit"+q))
		if w.Code != http.StatusBadRequest {
			t.Errorf("%s: got %d, want 400", q, w.Code)
		}
	}
}

// noAuditReader answers with nothing; the filter tests never reach it.
type noAuditReader struct{}

func (noAuditReader) ListAudit(context.Context, ports.AuditQuery) ([]ports.AuditRow, error) {
	return nil, nil
}
func (noAuditReader) SecuritySummary(context.Context) (ports.SecuritySummary, error) {
	return ports.SecuritySummary{}, nil
}
