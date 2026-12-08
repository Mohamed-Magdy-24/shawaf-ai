package httpapi

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// fakeMediaViolations mirrors the ViolationStore contract in memory; only
// ViolationSnapshotPath carries behaviour the evidence handlers need.
type fakeMediaViolations struct {
	paths map[string]map[string]string // siteID -> violationID -> stored snapshot path
}

func (f *fakeMediaViolations) ListViolations(context.Context, string, ports.ViolationFilter) ([]ports.ViolationRecord, error) {
	return nil, nil
}
func (f *fakeMediaViolations) CreateViolation(context.Context, ports.NewViolation) error { return nil }
func (f *fakeMediaViolations) FindViolation(_ context.Context, siteID, violationID string) (ports.ViolationRecord, bool) {
	if _, err := f.ViolationSnapshotPath(context.Background(), siteID, violationID); err != nil {
		return ports.ViolationRecord{}, false
	}
	return ports.ViolationRecord{ID: violationID, SiteID: siteID}, true
}
func (f *fakeMediaViolations) TransitionViolation(context.Context, string, string, string, string, string, time.Time) (ports.ViolationRecord, error) {
	return ports.ViolationRecord{}, nil
}
func (f *fakeMediaViolations) ViolationSnapshotPath(_ context.Context, siteID, violationID string) (string, error) {
	if byID, ok := f.paths[siteID]; ok {
		if p, ok := byID[violationID]; ok {
			return p, nil
		}
	}
	return "", ports.ErrNotFound
}
func (f *fakeMediaViolations) OpenViolationPersonIDs(context.Context, string) (map[string]bool, error) {
	return nil, nil
}
func (f *fakeMediaViolations) ScanViolations(context.Context, string, func(ports.ViolationRecord)) error {
	return nil
}
func (f *fakeMediaViolations) ExportViolations(context.Context, string, ports.ViolationExportFilter) ([]ports.ViolationExportRow, error) {
	return nil, nil
}

// fakeMediaSessions answers the session re-check; valid=false simulates a
// session revoked after the ticket was minted.
type fakeMediaSessions struct{ valid bool }

func (f *fakeMediaSessions) IsTokenRevoked(context.Context, string) (bool, error) {
	return !f.valid, nil
}
func (f *fakeMediaSessions) GetOperatorState(context.Context, string) (ports.OperatorState, error) {
	return ports.OperatorState{Role: "operator"}, nil
}
func (f *fakeMediaSessions) SessionStillValid(context.Context, string, int64, string, string) bool {
	return f.valid
}
func (f *fakeMediaSessions) ListOperators(context.Context) ([]ports.OperatorSummary, error) {
	return nil, nil
}
func (f *fakeMediaSessions) SetOperatorDisabled(context.Context, string, bool) (int64, error) {
	return 0, nil
}
func (f *fakeMediaSessions) DeleteOperator(context.Context, string) (int64, error) { return 0, nil }

const (
	mediaSiteA  = "11111111-1111-4111-8111-111111111111"
	mediaSiteB  = "22222222-2222-4222-8222-222222222222"
	mediaViolA  = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
	mediaViolA2 = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
)

// mediaServer builds a Server whose evidence dir holds one violation's
// snapshot (snap.jpg) and clip (snap.mp4) inside site A's tenant folder.
func mediaServer(t *testing.T) (*Server, *fakeMediaSessions) {
	t.Helper()
	dir := t.TempDir()
	siteDir := filepath.Join(dir, mediaSiteA, "evidence")
	if err := os.MkdirAll(siteDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(siteDir, "snap.jpg"), []byte("jpeg-bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(siteDir, "snap.mp4"), []byte("mp4-bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	sessions := &fakeMediaSessions{valid: true}
	s := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	s.violations = &fakeMediaViolations{paths: map[string]map[string]string{
		mediaSiteA: {mediaViolA: mediaSiteA + "/evidence/snap.jpg"},
	}}
	s.sessions = sessions
	s.SetEvidenceDir(dir)
	return s, sessions
}

func mediaClaims(sites ...string) *UserClaims {
	return &UserClaims{
		UserID: "op-1", FullName: "Operator One", Role: "operator", SiteIDs: sites,
		RegisteredClaims: jwt.RegisteredClaims{
			ID:        "sess-1",
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour)),
		},
	}
}

func mintRequest(s *Server, id, kind string, claims *UserClaims) *httptest.ResponseRecorder {
	body := strings.NewReader(`{"kind":"` + kind + `"}`)
	r := httptest.NewRequest(http.MethodPost, "/api/v1/violations/"+id+"/media-ticket", body)
	if claims != nil {
		r = r.WithContext(context.WithValue(r.Context(), "user_claims", claims))
	}
	rec := httptest.NewRecorder()
	s.handleMediaTicketMint(rec, r, id)
	return rec
}

func mintTicket(t *testing.T, s *Server, id, kind string, sites ...string) (raw, url string) {
	t.Helper()
	rec := mintRequest(s, id, kind, mediaClaims(sites...))
	if rec.Code != http.StatusOK {
		t.Fatalf("mint %s for %s: want 200, got %d (%s)", kind, id, rec.Code, rec.Body.String())
	}
	var out struct {
		Ticket    string `json:"ticket"`
		URL       string `json:"url"`
		ExpiresIn int    `json:"expires_in"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("mint response is not JSON: %v", err)
	}
	if out.Ticket == "" || out.URL == "" || out.ExpiresIn != 120 {
		t.Fatalf("mint response incomplete: %+v", out)
	}
	return out.Ticket, out.URL
}

// serveViaMux runs a request through the real route table, so the media
// ticket gate is exercised exactly as in production.
func serveViaMux(s *Server, method, url string, headers map[string]string) *httptest.ResponseRecorder {
	mux := http.NewServeMux()
	s.RegisterRoutes(mux)
	r := httptest.NewRequest(method, url, nil)
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, r)
	return rec
}

func TestMediaTicketMintRequiresSessionAndValidKind(t *testing.T) {
	s, _ := mediaServer(t)
	if rec := mintRequest(s, mediaViolA, "clip", nil); rec.Code != http.StatusUnauthorized {
		t.Fatalf("mint without a session: want 401, got %d", rec.Code)
	}
	if rec := mintRequest(s, mediaViolA, "video", mediaClaims(mediaSiteA)); rec.Code != http.StatusBadRequest {
		t.Fatalf("mint with an unknown kind: want 400, got %d", rec.Code)
	}
	r := httptest.NewRequest(http.MethodGet, "/api/v1/violations/"+mediaViolA+"/media-ticket", nil)
	r = r.WithContext(context.WithValue(r.Context(), "user_claims", mediaClaims(mediaSiteA)))
	rec := httptest.NewRecorder()
	s.handleMediaTicketMint(rec, r, mediaViolA)
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET on the mint route: want 405, got %d", rec.Code)
	}
	if rec := mintRequest(s, "not-a-uuid", "clip", mediaClaims(mediaSiteA)); rec.Code != http.StatusNotFound {
		t.Fatalf("mint for a malformed id: want 404, got %d", rec.Code)
	}
}

func TestMediaTicketMintCrossSiteIsNotFound(t *testing.T) {
	s, _ := mediaServer(t)
	if rec := mintRequest(s, mediaViolA, "clip", mediaClaims(mediaSiteB)); rec.Code != http.StatusNotFound {
		t.Fatalf("mint for another tenant's violation: want 404, got %d", rec.Code)
	}
	if rec := mintRequest(s, mediaViolA2, "clip", mediaClaims(mediaSiteA)); rec.Code != http.StatusNotFound {
		t.Fatalf("mint for a missing violation: want 404, got %d", rec.Code)
	}
}

func TestMediaTicketServesOnlyTheBoundAsset(t *testing.T) {
	s, _ := mediaServer(t)

	_, clipURL := mintTicket(t, s, mediaViolA, "clip", mediaSiteA)
	rec := serveViaMux(s, http.MethodGet, clipURL, nil)
	if rec.Code != http.StatusOK || rec.Body.String() != "mp4-bytes" || rec.Header().Get("Content-Type") != "video/mp4" {
		t.Fatalf("ticketed clip: want 200 mp4-bytes video/mp4, got %d %q %q", rec.Code, rec.Body.String(), rec.Header().Get("Content-Type"))
	}
	// A media element re-requests the URL to seek: the ticket stays valid
	// inside its window, and Range requests are answered by the file server.
	rec = serveViaMux(s, http.MethodGet, clipURL, map[string]string{"Range": "bytes=0-2"})
	if rec.Code != http.StatusPartialContent || rec.Body.String() != "mp4" {
		t.Fatalf("ticketed clip range: want 206 mp4, got %d %q", rec.Code, rec.Body.String())
	}
	rec = serveViaMux(s, http.MethodGet, clipURL, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("ticketed clip second full fetch: want 200, got %d", rec.Code)
	}

	_, snapURL := mintTicket(t, s, mediaViolA, "snapshot", mediaSiteA)
	rec = serveViaMux(s, http.MethodGet, snapURL, nil)
	if rec.Code != http.StatusOK || rec.Body.String() != "jpeg-bytes" {
		t.Fatalf("ticketed snapshot: want 200 jpeg-bytes, got %d %q", rec.Code, rec.Body.String())
	}
}

func TestMediaTicketWrongAssetExpiredAndTampered(t *testing.T) {
	s, _ := mediaServer(t)
	raw, clipURL := mintTicket(t, s, mediaViolA, "clip", mediaSiteA)

	// The clip ticket does not open the snapshot of the same violation.
	snapURL := "/api/v1/violations/" + mediaViolA + "/snapshot?" + mediaTicketParam + "=" + raw
	if rec := serveViaMux(s, http.MethodGet, snapURL, nil); rec.Code != http.StatusNotFound {
		t.Fatalf("clip ticket on snapshot: want 404, got %d", rec.Code)
	}
	// Nor a different violation's clip.
	otherURL := "/api/v1/violations/" + mediaViolA2 + "/clip?" + mediaTicketParam + "=" + raw
	if rec := serveViaMux(s, http.MethodGet, otherURL, nil); rec.Code != http.StatusNotFound {
		t.Fatalf("ticket on another violation: want 404, got %d", rec.Code)
	}
	// A tampered value is just an unknown ticket.
	tampered := raw[:len(raw)-1] + "A"
	if raw == tampered {
		tampered = raw[:len(raw)-1] + "B"
	}
	badURL := "/api/v1/violations/" + mediaViolA + "/clip?" + mediaTicketParam + "=" + tampered
	if rec := serveViaMux(s, http.MethodGet, badURL, nil); rec.Code != http.StatusNotFound {
		t.Fatalf("tampered ticket: want 404, got %d", rec.Code)
	}
	if rec := serveViaMux(s, http.MethodGet, "/api/v1/violations/"+mediaViolA+"/clip?"+mediaTicketParam+"=nonsense", nil); rec.Code != http.StatusNotFound {
		t.Fatalf("unknown ticket: want 404, got %d", rec.Code)
	}
	// Expiry: age the stored ticket past its window.
	s.mediaTickets.mu.Lock()
	s.mediaTickets.tickets[mediaTicketKey(raw)].ExpiresAt = time.Now().Add(-time.Second)
	s.mediaTickets.mu.Unlock()
	if rec := serveViaMux(s, http.MethodGet, clipURL, nil); rec.Code != http.StatusNotFound {
		t.Fatalf("expired ticket: want 404, got %d", rec.Code)
	}
}

func TestMediaTicketDiesWithTheSession(t *testing.T) {
	s, sessions := mediaServer(t)
	_, clipURL := mintTicket(t, s, mediaViolA, "clip", mediaSiteA)
	if rec := serveViaMux(s, http.MethodGet, clipURL, nil); rec.Code != http.StatusOK {
		t.Fatalf("ticket while the session lives: want 200, got %d", rec.Code)
	}
	sessions.valid = false
	if rec := serveViaMux(s, http.MethodGet, clipURL, nil); rec.Code != http.StatusNotFound {
		t.Fatalf("ticket after the session is revoked: want 404, got %d", rec.Code)
	}
}

func TestMediaTicketCannotEscapeTheTenantFolder(t *testing.T) {
	s, _ := mediaServer(t)
	// The stored path points into site B's folder; the ticket is bound to
	// site A, so the shared containment check must refuse it.
	s.violations = &fakeMediaViolations{paths: map[string]map[string]string{
		mediaSiteA: {mediaViolA: mediaSiteB + "/evidence/snap.jpg"},
	}}
	_, clipURL := mintTicket(t, s, mediaViolA, "clip", mediaSiteA)
	if rec := serveViaMux(s, http.MethodGet, clipURL, nil); rec.Code != http.StatusNotFound {
		t.Fatalf("ticket serving another tenant's folder: want 404, got %d", rec.Code)
	}
}

func TestMediaTicketParamAuthenticatesNothingElse(t *testing.T) {
	s, _ := mediaServer(t)
	raw, _ := mintTicket(t, s, mediaViolA, "clip", mediaSiteA)
	q := "?" + mediaTicketParam + "=" + raw
	for _, tc := range []struct{ method, url string }{
		{http.MethodGet, "/api/v1/violations/" + mediaViolA + q},                   // violation record, not evidence
		{http.MethodPost, "/api/v1/violations/" + mediaViolA + "/acknowledge" + q}, // a mutation action
		{http.MethodPost, "/api/v1/violations/" + mediaViolA + "/clip" + q},        // gate is GET/HEAD only
		{http.MethodGet, "/api/v1/events" + q},                                     // a different endpoint entirely
		{http.MethodGet, "/api/v1/violations/" + mediaViolA + "/media-ticket" + q}, // the mint route itself
	} {
		if rec := serveViaMux(s, tc.method, tc.url, nil); rec.Code != http.StatusUnauthorized {
			t.Errorf("%s %s with a media ticket: want 401, got %d", tc.method, tc.url, rec.Code)
		}
	}
	// And the evidence routes still demand a Bearer token when no ticket is carried.
	if rec := serveViaMux(s, http.MethodGet, "/api/v1/violations/"+mediaViolA+"/clip", nil); rec.Code != http.StatusUnauthorized {
		t.Fatalf("clip without ticket or token: want 401, got %d", rec.Code)
	}
}

func TestBearerEvidencePathUnchanged(t *testing.T) {
	s, _ := mediaServer(t)
	call := func(claims *UserClaims) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodGet, "/api/v1/violations/"+mediaViolA+"/clip", nil)
		if claims != nil {
			r = r.WithContext(context.WithValue(r.Context(), "user_claims", claims))
		}
		rec := httptest.NewRecorder()
		s.handleViolationClip(rec, r, mediaViolA)
		return rec
	}
	if rec := call(mediaClaims(mediaSiteA)); rec.Code != http.StatusOK || rec.Body.String() != "mp4-bytes" {
		t.Fatalf("bearer clip for the owning operator: want 200 mp4-bytes, got %d %q", rec.Code, rec.Body.String())
	}
	if rec := call(nil); rec.Code != http.StatusForbidden {
		t.Fatalf("clip without claims: want 403, got %d", rec.Code)
	}
	if rec := call(mediaClaims(mediaSiteB)); rec.Code != http.StatusNotFound {
		t.Fatalf("bearer clip for another tenant: want 404, got %d", rec.Code)
	}
}

func TestMediaTicketStoreKeepsOnlyHashes(t *testing.T) {
	st := newMediaTicketStore()
	raw, err := st.mint(&mediaTicket{SiteID: mediaSiteA, UserID: "op-1", ViolationID: mediaViolA, Kind: mediaKindClip})
	if err != nil {
		t.Fatal(err)
	}
	if _, leaked := st.tickets[raw]; leaked {
		t.Fatal("the raw ticket must never be a store key")
	}
	got, ok := st.validate(raw)
	if !ok || got.SiteID != mediaSiteA || got.Kind != mediaKindClip {
		t.Fatalf("validate round-trip: ok=%v ticket=%+v", ok, got)
	}
	if _, ok := st.validate(""); ok {
		t.Fatal("an empty ticket must not validate")
	}
	if _, ok := st.validate(raw + "x"); ok {
		t.Fatal("an extended ticket must not validate")
	}
}
