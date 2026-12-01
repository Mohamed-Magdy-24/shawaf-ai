package httpapi

import (
	"context"
	"database/sql"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

type incidentRecordingRepo struct {
	domain.EventRepository
	err   error
	at    time.Time
	actor string
}

func (f *incidentRecordingRepo) UpdateEventState(ctx context.Context, site, id string, at time.Time, state domain.EventState, reason, actor string) error {
	f.at = at
	f.actor = actor
	return f.err
}
func TestIncidentMutationLooksUpRealKeyAndPropagatesFailure(t *testing.T) {
	for _, tc := range []struct {
		err  error
		want int
	}{{nil, 200}, {sql.ErrNoRows, 404}, {domain.ErrInvalidState, 409}} {
		repo := &incidentRecordingRepo{err: tc.err}
		s := NewServer(nil, repo, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
		r := httptest.NewRequest(http.MethodPost, "/", nil)
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", &UserClaims{UserID: "operator", Role: "factory_operator", SiteIDs: []string{"11111111-1111-1111-1111-111111111111"}}))
		w := httptest.NewRecorder()
		s.handleIncidentAction(w, r, "11111111-1111-1111-1111-111111111111", "worker-event", "RESOLVE")
		if w.Code != tc.want {
			t.Fatalf("want %d, got %d: %s", tc.want, w.Code, w.Body.String())
		}
		if !repo.at.IsZero() {
			t.Fatal("action substituted wall-clock time for event lookup")
		}
		if repo.actor != "operator" {
			t.Fatal("actor not bound to claims")
		}
	}
}
