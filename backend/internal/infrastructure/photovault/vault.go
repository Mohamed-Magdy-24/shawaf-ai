// Package photovault seals employee photos at rest with AES-256-GCM.
// The key is derived from the server secret with a purpose label, so it differs from the camera key.
package photovault

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"io"
)

const minSecretLen = 32

var ErrBadCiphertext = errors.New("photo could not be opened")

type Vault struct{ gcm cipher.AEAD }

// New returns a vault bound to secret. A short secret is refused rather than weakened.
func New(secret string) (*Vault, error) {
	if len(secret) < minSecretLen {
		return nil, errors.New("photo vault secret must be at least 32 characters")
	}
	key := sha256.Sum256([]byte("shawaf/employee-photo/v1|" + secret))
	block, err := aes.NewCipher(key[:])
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return &Vault{gcm: gcm}, nil
}

// Seal encrypts plain. aad binds the ciphertext to its owner (site, employee) so a row copied to
// another employee fails to open.
func (v *Vault) Seal(plain, aad []byte) ([]byte, error) {
	nonce := make([]byte, v.gcm.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return nil, err
	}
	return v.gcm.Seal(nonce, nonce, plain, aad), nil
}

func (v *Vault) Open(sealed, aad []byte) ([]byte, error) {
	n := v.gcm.NonceSize()
	if len(sealed) < n+v.gcm.Overhead() {
		return nil, ErrBadCiphertext
	}
	plain, err := v.gcm.Open(nil, sealed[:n], sealed[n:], aad)
	if err != nil {
		return nil, ErrBadCiphertext
	}
	return plain, nil
}
