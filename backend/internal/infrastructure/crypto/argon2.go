package crypto

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"time"

	"golang.org/x/crypto/argon2"
)

var (
	ErrInvalidHash         = errors.New("argon2: invalid encoded hash format")
	ErrIncompatibleVersion = errors.New("argon2: incompatible argon2 version")
	// ErrBusy means too many password hashes are already running. Each one needs argonMemory,
	// so an unbounded number would exhaust RAM; callers answer 503 and the client retries.
	ErrBusy = errors.New("argon2: too many concurrent password checks")
)

const (
	// maxConcurrentHashes bounds peak hashing memory to about maxConcurrentHashes x 64 MB.
	maxConcurrentHashes = 4
	hashQueueWait       = 2 * time.Second
)

var hashGate = make(chan struct{}, maxConcurrentHashes)

func acquireHashSlot() bool {
	t := time.NewTimer(hashQueueWait)
	defer t.Stop()
	select {
	case hashGate <- struct{}{}:
		return true
	case <-t.C:
		return false
	}
}

func releaseHashSlot() { <-hashGate }

const (
	argonMemory      = 64 * 1024 // 64MB
	argonIterations  = 3
	argonParallelism = 4
	argonKeyLength   = 32
	argonSaltLength  = 16
)

// HashPassword hashes a raw password using Argon2id with production security parameters
func HashPassword(password string) (string, error) {
	salt := make([]byte, argonSaltLength)
	if _, err := rand.Read(salt); err != nil {
		return "", fmt.Errorf("generate salt: %w", err)
	}

	if !acquireHashSlot() {
		return "", ErrBusy
	}
	hash := argon2.IDKey([]byte(password), salt, argonIterations, argonMemory, argonParallelism, argonKeyLength)
	releaseHashSlot()

	b64Salt := base64.RawStdEncoding.EncodeToString(salt)
	b64Hash := base64.RawStdEncoding.EncodeToString(hash)

	encoded := fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s",
		argon2.Version, argonMemory, argonIterations, argonParallelism, b64Salt, b64Hash)

	return encoded, nil
}

// VerifyPassword verifies a raw password against an Argon2id encoded hash
func VerifyPassword(password, encodedHash string) (bool, error) {
	parts := strings.Split(encodedHash, "$")
	if len(parts) != 6 {
		return false, ErrInvalidHash
	}

	if parts[1] != "argon2id" {
		return false, ErrInvalidHash
	}

	var version int
	if _, err := fmt.Sscanf(parts[2], "v=%d", &version); err != nil {
		return false, ErrInvalidHash
	}
	if version != argon2.Version {
		return false, ErrIncompatibleVersion
	}

	var memory uint32
	var iterations uint32
	var parallelism uint8
	if _, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &memory, &iterations, &parallelism); err != nil {
		return false, ErrInvalidHash
	}

	salt, err := base64.RawStdEncoding.DecodeString(parts[4])
	if err != nil {
		return false, fmt.Errorf("decode salt: %w", err)
	}

	hash, err := base64.RawStdEncoding.DecodeString(parts[5])
	if err != nil {
		return false, fmt.Errorf("decode hash: %w", err)
	}

	if !acquireHashSlot() {
		return false, ErrBusy
	}
	computedHash := argon2.IDKey([]byte(password), salt, iterations, memory, parallelism, uint32(len(hash)))
	releaseHashSlot()

	if subtle.ConstantTimeCompare(hash, computedHash) == 1 {
		return true, nil
	}
	return false, nil
}
