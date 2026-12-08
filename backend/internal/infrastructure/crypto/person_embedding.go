package crypto

import (
	"errors"
	"strings"
)

// PersonEmbeddingPrefix marks a face embedding sealed by
// EncryptPersonEmbedding. Embeddings are biometric material: they are
// stored only in this sealed form, under the same AES-256-GCM discipline
// and deployment key as camera credentials, and are never served back by
// the API (enrollment is write-only; matching happens on the edge agent).
const PersonEmbeddingPrefix = "enc:person:v1:"

// EncryptPersonEmbedding seals one embedding (its JSON encoding) for
// storage in persons.face_embedding_enc.
func EncryptPersonEmbedding(plain string) (string, error) {
	if len(cameraKey()) < 32 {
		return "", errors.New("person embedding encryption key is required")
	}
	if strings.HasPrefix(plain, PersonEmbeddingPrefix) {
		return plain, nil
	}
	v, e := Encrypt(plain, cameraKey())
	if e != nil {
		return "", e
	}
	return PersonEmbeddingPrefix + v, nil
}

// DecryptPersonEmbedding opens a value sealed by EncryptPersonEmbedding.
// It exists for the registry sync that provisions edge agents; operator
// endpoints never call it.
func DecryptPersonEmbedding(raw string) (string, error) {
	if !strings.HasPrefix(raw, PersonEmbeddingPrefix) {
		return "", errors.New("person embedding must be migrated to encrypted storage")
	}
	if len(cameraKey()) < 32 {
		return "", errors.New("person embedding encryption key is required")
	}
	return Decrypt(strings.TrimPrefix(raw, PersonEmbeddingPrefix), cameraKey())
}
