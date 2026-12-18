package httpapi

import (
	"net/http"
	"sync"
	"time"
)

// Idempotency-Key support for operator mutations. Edge ingestion already
// carries its own idempotency key; operator creates (camera, person, zone)
// did not, so a retried or double-submitted POST created duplicates. When a
// client sends Idempotency-Key on a non-GET /api/ request, the first response
// (status + body, capped) is replayed for repeats of the same
// user+method+path+key within the TTL instead of re-running the handler.
//
// Honest limits: the store is in-process and bounded — a restart forgets it,
// and multiple edged replicas would each replay independently. That matches
// the single-host deployment; move to Postgres before scaling out. Requests
// without the header are untouched, and streaming/websocket routes are never
// wrapped (integration point is authMiddleware, after claims validation).
const (
	idempotencyTTL        = 10 * time.Minute
	idempotencyMaxEntries = 4096
	idempotencyMaxBody    = 64 << 10
	idempotencyMaxKeyLen  = 128
)

type idempotentResponse struct {
	status      int
	body        []byte
	contentType string
	expires     time.Time
}

type idempotencyStore struct {
	mu      sync.Mutex
	entries map[string]idempotentResponse
}

var idempotency = &idempotencyStore{entries: map[string]idempotentResponse{}}

func (s *idempotencyStore) get(key string, now time.Time) (idempotentResponse, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, ok := s.entries[key]
	if !ok || now.After(e.expires) {
		delete(s.entries, key)
		return idempotentResponse{}, false
	}
	return e, true
}

func (s *idempotencyStore) put(key string, e idempotentResponse, now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.entries) >= idempotencyMaxEntries {
		for k, v := range s.entries { // evict expired first; still full -> drop oldest-expiring
			if now.After(v.expires) {
				delete(s.entries, k)
			}
		}
	}
	if len(s.entries) >= idempotencyMaxEntries {
		return // full of live entries: serve normally, just don't cache
	}
	s.entries[key] = e
}

type captureWriter struct {
	http.ResponseWriter
	status   int
	body     []byte
	overflow bool
}

// Unwrap lets http.ResponseController reach the underlying writer
// (flush/hijack/deadlines) through the capture layer.
func (c *captureWriter) Unwrap() http.ResponseWriter { return c.ResponseWriter }

func (c *captureWriter) WriteHeader(status int) {
	c.status = status
	c.ResponseWriter.WriteHeader(status)
}

func (c *captureWriter) Write(b []byte) (int, error) {
	if len(c.body)+len(b) <= idempotencyMaxBody {
		c.body = append(c.body, b...)
	} else {
		// Too large to replay faithfully: remember that, so a truncated
		// body is never stored and replayed as if it were the whole one.
		c.overflow = true
	}
	return c.ResponseWriter.Write(b)
}

// serveIdempotent runs next, replaying a stored response when the request
// carries a repeat Idempotency-Key. Only 2xx/4xx handler outcomes are stored;
// a 5xx is never replayed, so a retry after a server fault really retries.
func serveIdempotent(w http.ResponseWriter, r *http.Request, claims *UserClaims, next http.HandlerFunc) {
	key := r.Header.Get("Idempotency-Key")
	if key == "" || len(key) > idempotencyMaxKeyLen || r.Method == http.MethodGet ||
		r.Method == http.MethodHead || claims == nil {
		next(w, r)
		return
	}
	storeKey := claims.UserID + "|" + r.Method + "|" + r.URL.Path + "|" + key
	if e, ok := idempotency.get(storeKey, time.Now()); ok {
		w.Header().Set("Idempotency-Replayed", "true")
		if e.contentType != "" {
			w.Header().Set("Content-Type", e.contentType)
		}
		w.WriteHeader(e.status)
		_, _ = w.Write(e.body)
		return
	}
	cw := &captureWriter{ResponseWriter: w, status: http.StatusOK}
	next(cw, r)
	if cw.status < 500 && !cw.overflow {
		now := time.Now()
		idempotency.put(storeKey, idempotentResponse{
			status: cw.status, body: cw.body,
			contentType: w.Header().Get("Content-Type"),
			expires:     now.Add(idempotencyTTL),
		}, now)
	}
}
