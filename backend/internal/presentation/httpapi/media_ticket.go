package httpapi

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Media tickets are the ADR-017 WebSocket ticket pattern applied to evidence
// media. A <video> element cannot attach an Authorization header, so the
// player cannot use the Bearer-only clip/snapshot endpoints directly; it used
// to download the whole clip through the JSON client before playing. Now the
// authenticated app mints a ticket for one asset and hands the media element
// a URL carrying it.
//
// Two deliberate differences from the WebSocket ticket, both forced by how
// media elements fetch: the ticket lives 120 s instead of 30 s, and it is
// reusable inside that window instead of burned on first use. A WebSocket
// upgrade is a single atomic handshake, so burning costs nothing there. A
// media element issues an open-ended series of GET and Range requests for
// one playback (open, seek, resume), and the first full GET already delivers
// the asset to whoever holds the URL — burning the ticket after it would
// break seeking without clawing back a single byte. The protection is the
// binding instead: one violation, one kind (clip or snapshot), one site, one
// operator, a session re-check on every use, and a two-minute life.
//
// Tickets are 256-bit random values. The store keeps only their SHA-256
// hashes, so a memory dump of the store does not leak a usable ticket. The
// query parameter is honoured on the violation clip/snapshot GET/HEAD routes
// only; every other endpoint ignores it (see mediaTicketGate).

const mediaTicketTTL = 120 * time.Second
const mediaTicketParam = "media_ticket"

const (
	mediaKindClip     = "clip"
	mediaKindSnapshot = "snapshot"
)

type mediaTicket struct {
	SiteID      string
	UserID      string
	ViolationID string
	Kind        string
	ExpiresAt   time.Time
	// Check re-validates the minting session at use time, exactly like the
	// WebSocket ticket's Check. Nil means no re-check was registered.
	Check func() bool
}

type mediaTicketStore struct {
	mu      sync.Mutex
	tickets map[string]*mediaTicket // keyed by SHA-256 of the raw ticket
}

func newMediaTicketStore() *mediaTicketStore {
	return &mediaTicketStore{tickets: make(map[string]*mediaTicket)}
}

func mediaTicketKey(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

// mint issues a ticket for t (ExpiresAt is set here) and returns the raw
// value to hand to the client. Only its hash is kept.
func (st *mediaTicketStore) mint(t *mediaTicket) (string, error) {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	raw := base64.RawURLEncoding.EncodeToString(buf)
	t.ExpiresAt = time.Now().Add(mediaTicketTTL)
	st.mu.Lock()
	defer st.mu.Unlock()
	st.sweepLocked(time.Now())
	st.tickets[mediaTicketKey(raw)] = t
	return raw, nil
}

// validate reports the ticket bound to raw, or false when the value is
// unknown, expired, or its minting session no longer validates. A failed
// validation never burns a ticket: the value is 256 random bits, so guessing
// is not a channel, and burning on mismatch would only let a leaked value be
// used to deny the owner their own playback window.
func (st *mediaTicketStore) validate(raw string) (*mediaTicket, bool) {
	if raw == "" {
		return nil, false
	}
	key := mediaTicketKey(raw)
	st.mu.Lock()
	defer st.mu.Unlock()
	t, ok := st.tickets[key]
	if !ok {
		return nil, false
	}
	if time.Now().After(t.ExpiresAt) {
		delete(st.tickets, key)
		return nil, false
	}
	if t.Check != nil && !t.Check() {
		return nil, false
	}
	return t, true
}

func (st *mediaTicketStore) sweepLocked(now time.Time) {
	for k, t := range st.tickets {
		if now.After(t.ExpiresAt) {
			delete(st.tickets, k)
		}
	}
}

// mediaTicketStore returns the server's ticket store, creating it on first
// use so a Server assembled outside NewServer still works.
func (s *Server) mediaTicketStore() *mediaTicketStore {
	s.mediaTicketsOnce.Do(func() {
		if s.mediaTickets == nil {
			s.mediaTickets = newMediaTicketStore()
		}
	})
	return s.mediaTickets
}

// handleMediaTicketMint serves POST /api/v1/violations/{id}/media-ticket with
// a JSON body {"kind": "clip" | "snapshot"}. It runs behind authMiddleware:
// the caller is an authenticated operator, and the violation must live in one
// of the caller's sites (admins: any active site) — the same tenant
// resolution the Bearer evidence path performs, so minting reveals nothing
// about violations in other tenants (they answer 404, like a missing one).
func (s *Server) handleMediaTicketMint(w http.ResponseWriter, r *http.Request, id string) {
	if r.Method != http.MethodPost {
		s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "method not allowed", nil)
		return
	}
	if _, err := uuid.Parse(id); err != nil {
		http.NotFound(w, r)
		return
	}
	claims, _ := r.Context().Value("user_claims").(*UserClaims)
	if claims == nil || claims.UserID == "" || claims.ExpiresAt == nil {
		s.writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "authenticated operator session required for media ticket", nil)
		return
	}
	var req struct {
		Kind string `json:"kind"`
	}
	_ = json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req)
	if req.Kind != mediaKindClip && req.Kind != mediaKindSnapshot {
		s.writeError(w, http.StatusBadRequest, "INVALID_KIND", "kind must be clip or snapshot", nil)
		return
	}
	if s.violations == nil {
		s.writeError(w, http.StatusServiceUnavailable, "DATABASE_UNAVAILABLE", "database unavailable", nil)
		return
	}
	sites := claims.SiteIDs
	if claims.Role == "admin" {
		sites = s.getActiveSiteIDs(r.Context())
	}
	for _, site := range sites {
		_, err := s.violations.ViolationSnapshotPath(r.Context(), site, id)
		if errors.Is(err, ports.ErrNotFound) {
			continue
		}
		if err != nil {
			s.writeError(w, http.StatusInternalServerError, "QUERY_FAILED", "snapshot lookup failed", nil)
			return
		}
		raw, err := s.mediaTicketStore().mint(&mediaTicket{
			SiteID: site, UserID: claims.UserID, ViolationID: id, Kind: req.Kind,
			Check: func() bool { return s.liveSessionValid(claims, site) },
		})
		if err != nil {
			s.writeError(w, http.StatusInternalServerError, "TICKET_FAILED", "could not issue media ticket", nil)
			return
		}
		s.LogAuditAction(r.Context(), site, claims.UserID, "MEDIA_TICKET_MINTED", "media_tickets", map[string]interface{}{
			"operator": claims.FullName, "violation_id": id, "kind": req.Kind,
		})
		url := "/api/v1/violations/" + id + "/" + req.Kind + "?" + mediaTicketParam + "=" + raw
		expiresIn := int(mediaTicketTTL / time.Second)
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data": map[string]interface{}{
				"ticket": raw, "expires_in": expiresIn, "url": url,
			},
			"ticket": raw, "expires_in": expiresIn, "url": url,
		})
		return
	}
	s.writeError(w, http.StatusNotFound, "NOT_FOUND", "violation not found", nil)
}

// mediaTicketGate wraps the violation sub-route handler. A GET or HEAD for a
// clip/snapshot that carries a media ticket goes straight to the handler,
// which validates the ticket itself; every other request — including a
// media_ticket parameter anywhere else — takes the normal Bearer path. The
// parameter alone never authenticates anything: the gate only skips the
// header check for the two evidence actions, and the handler still answers
// 404 unless the ticket is valid for exactly that asset.
func (s *Server) mediaTicketGate(next http.HandlerFunc) http.HandlerFunc {
	authed := s.authMiddleware(next)
	return func(w http.ResponseWriter, r *http.Request) {
		if isMediaTicketRequest(r) {
			next(w, r)
			return
		}
		authed(w, r)
	}
}

func isMediaTicketRequest(r *http.Request) bool {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return false
	}
	if r.URL.Query().Get(mediaTicketParam) == "" {
		return false
	}
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	// api v1 violations {id} clip|snapshot
	return len(parts) == 5 && parts[0] == "api" && parts[1] == "v1" && parts[2] == "violations" &&
		(parts[4] == mediaKindClip || parts[4] == mediaKindSnapshot)
}
