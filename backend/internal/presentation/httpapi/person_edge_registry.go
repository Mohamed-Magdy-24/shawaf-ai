package httpapi

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"math"
	"net/http"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

// The edge person-registry sync: how an edge agent receives the site's
// enrolled-person embeddings for its in-memory matcher.
//
// This is the ONLY endpoint that ever opens a sealed embedding
// (crypto.DecryptPersonEmbedding exists for it alone). Operator
// endpoints never call it — enrollment is write-only from the UI. The
// document goes to the site's own edge agents over the worker channel
// (workerAuthMiddleware), the embeddings live in the agent's memory
// only, and persons without an embedding are omitted: there is nothing
// to match them with yet.
//
// Wire encoding of one embedding (the worker's registry parser documents
// the same contract): base64 (standard alphabet) of the vector's
// float32 components in little-endian order, i.e. 4*len(vector) bytes.
// Embeddings are stored sealed as their JSON encoding ([]float64); the
// sync decrypts, narrows to float32 and encodes. A stored value that
// cannot be opened or parsed is skipped, never served raw — one corrupt
// enrollment must not leak ciphertext or wedge the whole sync.
//
// The version is an opaque content hash over the served entries: it
// changes exactly when the served registry changes, and an agent whose
// held version matches skips the document.
func (s *Server) handleEdgePersonRegistry(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}
	if s.personRegistry == nil {
		http.Error(w, `{"error":"person registry unavailable"}`, http.StatusServiceUnavailable)
		return
	}
	siteID := r.URL.Query().Get("site_id")
	if _, err := uuid.Parse(siteID); err != nil {
		http.Error(w, `{"error":"invalid payload"}`, http.StatusBadRequest)
		return
	}
	if !personEdgeSiteScope(w, r, siteID) {
		return
	}
	entries, err := s.personRegistry.ListRegistryEmbeddings(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	version := sha256.New()
	persons := make([]interface{}, 0, len(entries))
	for _, e := range entries {
		encoded, ok := encodeRegistryEmbedding(e.EmbeddingEnc)
		if !ok {
			continue
		}
		// The version covers the sealed values actually served, so a
		// re-sealed (rotated) embedding also moves the version.
		version.Write([]byte(e.PersonID))
		version.Write([]byte(e.BusinessID))
		sum := sha256.Sum256([]byte(e.EmbeddingEnc))
		version.Write(sum[:])
		persons = append(persons, map[string]interface{}{
			"person_id":   e.PersonID,
			"business_id": e.BusinessID,
			"full_name":   e.FullName,
			"embeddings":  []string{encoded},
		})
	}
	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id": siteID,
		"version": hex.EncodeToString(version.Sum(nil)),
		"persons": persons,
	})
}

// encodeRegistryEmbedding opens one sealed embedding and re-encodes it
// for the edge sync wire format documented above. False when the stored
// value cannot be opened or is not a usable vector.
func encodeRegistryEmbedding(sealed string) (string, bool) {
	plain, err := crypto.DecryptPersonEmbedding(sealed)
	if err != nil {
		return "", false
	}
	var dims []float64
	if err := json.Unmarshal([]byte(plain), &dims); err != nil {
		return "", false
	}
	if len(dims) == 0 || len(dims) > maxEmbeddingDims {
		return "", false
	}
	buf := make([]byte, 4*len(dims))
	for i, v := range dims {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return "", false
		}
		binary.LittleEndian.PutUint32(buf[4*i:], math.Float32bits(float32(v)))
	}
	return base64.StdEncoding.EncodeToString(buf), true
}
