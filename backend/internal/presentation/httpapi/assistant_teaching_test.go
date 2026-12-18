package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type fakeTeachingStore struct {
	classes []ports.TeachingClass
	actions map[string]ports.AssistantAction
}

func (f *fakeTeachingStore) ListTeachingClasses(context.Context, string) ([]ports.TeachingClass, error) {
	return f.classes, nil
}
func (f *fakeTeachingStore) CreateTeachingClass(_ context.Context, c ports.TeachingClass) (ports.TeachingClass, error) {
	c.ID = "11111111-1111-1111-1111-111111111111"
	f.classes = append(f.classes, c)
	return c, nil
}
func (f *fakeTeachingStore) UpdateTeachingClass(_ context.Context, _, _ string, c ports.TeachingClass) (ports.TeachingClass, error) {
	return c, nil
}
func (f *fakeTeachingStore) DeleteTeachingClass(context.Context, string, string) error { return nil }
func (f *fakeTeachingStore) ListTeachingExamples(context.Context, string, string, int) ([]ports.TeachingExample, error) {
	return nil, nil
}
func (f *fakeTeachingStore) AddTeachingExample(_ context.Context, e ports.TeachingExample) (ports.TeachingExample, error) {
	return e, nil
}
func (f *fakeTeachingStore) UpdateTeachingExample(_ context.Context, _, _, _, _ string) (ports.TeachingExample, error) {
	return ports.TeachingExample{}, nil
}
func (f *fakeTeachingStore) DeleteTeachingExample(context.Context, string, string) error { return nil }
func (f *fakeTeachingStore) ListClassAssignments(context.Context, string) ([]ports.ClassAssignment, error) {
	return nil, nil
}
func (f *fakeTeachingStore) PutClassAssignment(_ context.Context, a ports.ClassAssignment) (ports.ClassAssignment, error) {
	a.ID = "22222222-2222-2222-2222-222222222222"
	return a, nil
}
func (f *fakeTeachingStore) DeleteClassAssignment(context.Context, string, string) error { return nil }
func (f *fakeTeachingStore) TeachingReadiness(context.Context, string) ([]ports.ClassReadiness, error) {
	return nil, nil
}
func (f *fakeTeachingStore) CreateAssistantAction(_ context.Context, a ports.AssistantAction) (ports.AssistantAction, error) {
	a.ID = "33333333-3333-3333-3333-333333333333"
	a.Status = "proposed"
	if f.actions == nil {
		f.actions = map[string]ports.AssistantAction{}
	}
	f.actions[a.ID] = a
	return a, nil
}
func (f *fakeTeachingStore) ClaimAssistantAction(_ context.Context, _, id, actor string, now time.Time) (ports.AssistantAction, error) {
	a, ok := f.actions[id]
	if !ok || a.ActorID != actor || a.Status != "proposed" || !a.ExpiresAt.After(now) {
		return ports.AssistantAction{}, ports.ErrNotFound
	}
	a.Status = "executed"
	f.actions[id] = a
	return a, nil
}
func (f *fakeTeachingStore) RejectAssistantAction(_ context.Context, _, id, _ string) error {
	delete(f.actions, id)
	return nil
}

func assistantRequest(s *Server, role, path, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
	req = req.WithContext(context.WithValue(req.Context(), "user_claims",
		&UserClaims{UserID: "admin-1", Role: role}))
	rec := httptest.NewRecorder()
	parts := strings.Split(strings.Trim(path, "/"), "/")
	s.handleSiteAssistant(rec, req, "44444444-4444-4444-4444-444444444444", parts)
	return rec
}

func TestAssistantChatProposeThenConfirmCreatesClass(t *testing.T) {
	store := &fakeTeachingStore{}
	s := &Server{teaching: store}
	site := "44444444-4444-4444-4444-444444444444"

	rec := assistantRequest(s, "admin", "/api/v1/sites/"+site+"/assistant/chat",
		`{"message":"teach a class called damaged pallet: broken boards"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("chat status %d body %s", rec.Code, rec.Body.String())
	}
	var reply struct {
		Intent   string `json:"intent"`
		Proposal struct {
			ID string `json:"id"`
		} `json:"proposed_action"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &reply); err != nil {
		t.Fatal(err)
	}
	if reply.Intent != "teaching.create_class" || reply.Proposal.ID == "" {
		t.Fatalf("unexpected reply %+v", reply)
	}
	if len(store.classes) != 0 {
		t.Fatal("chat text alone must not create a class")
	}

	rec = assistantRequest(s, "admin",
		"/api/v1/sites/"+site+"/assistant/actions/"+reply.Proposal.ID+"/confirm", `{}`)
	if rec.Code != http.StatusOK || len(store.classes) != 1 ||
		store.classes[0].Slug != "damaged_pallet" {
		t.Fatalf("confirm status %d classes %+v body %s", rec.Code, store.classes, rec.Body.String())
	}

	// Single-use: confirming again is a 404, not a second class.
	rec = assistantRequest(s, "admin",
		"/api/v1/sites/"+site+"/assistant/actions/"+reply.Proposal.ID+"/confirm", `{}`)
	if rec.Code != http.StatusNotFound || len(store.classes) != 1 {
		t.Fatalf("replay status %d classes %d", rec.Code, len(store.classes))
	}
}

func TestAssistantWriteRefusedForOperatorAndUnknownClarifies(t *testing.T) {
	s := &Server{teaching: &fakeTeachingStore{}}
	site := "44444444-4444-4444-4444-444444444444"
	rec := assistantRequest(s, "operator", "/api/v1/sites/"+site+"/assistant/chat",
		`{"message":"teach a class called x"}`)
	if !strings.Contains(rec.Body.String(), "administrator") {
		t.Fatalf("operator write not refused: %s", rec.Body.String())
	}
	rec = assistantRequest(s, "admin", "/api/v1/sites/"+site+"/assistant/chat",
		`{"message":"what is the weather"}`)
	if !strings.Contains(rec.Body.String(), `"intent":"clarify"`) {
		t.Fatalf("unknown message must clarify, got %s", rec.Body.String())
	}
}

func TestSlugifyTeachingName(t *testing.T) {
	if got := SlugifyTeachingName("Damaged Pallet!"); got != "damaged_pallet" {
		t.Fatalf("slug %q", got)
	}
	if got := SlugifyTeachingName("باليتة مكسورة"); got != "" {
		t.Fatalf("arabic slug must be empty, got %q", got)
	}
}
