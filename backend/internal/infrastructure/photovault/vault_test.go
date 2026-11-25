package photovault

import (
	"bytes"
	"testing"
)

const secret = "0123456789abcdef0123456789abcdef"

func TestRoundTripAndNoPlaintextInCiphertext(t *testing.T) {
	v, _ := New(secret)
	plain := []byte("\xff\xd8\xff\xe0 face pixels face pixels")
	sealed, err := v.Seal(plain, []byte("site|emp"))
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(sealed, []byte("face pixels")) {
		t.Fatal("plaintext visible in ciphertext")
	}
	got, err := v.Open(sealed, []byte("site|emp"))
	if err != nil || !bytes.Equal(got, plain) {
		t.Fatalf("round trip failed: %v", err)
	}
}

func TestWrongKeyWrongOwnerAndTamperFail(t *testing.T) {
	v, _ := New(secret)
	other, _ := New("fedcba9876543210fedcba9876543210")
	sealed, _ := v.Seal([]byte("x"), []byte("a"))
	if _, err := other.Open(sealed, []byte("a")); err == nil {
		t.Fatal("wrong key opened it")
	}
	if _, err := v.Open(sealed, []byte("b")); err == nil {
		t.Fatal("another owner opened it")
	}
	sealed[len(sealed)-1] ^= 1
	if _, err := v.Open(sealed, []byte("a")); err == nil {
		t.Fatal("tampered data opened")
	}
	if _, err := v.Open([]byte("short"), nil); err == nil {
		t.Fatal("short input opened")
	}
}

func TestShortSecretRefused(t *testing.T) {
	if _, err := New("short"); err == nil {
		t.Fatal("short secret accepted")
	}
}

func TestSameInputSealsDifferently(t *testing.T) {
	v, _ := New(secret)
	a, _ := v.Seal([]byte("same"), nil)
	b, _ := v.Seal([]byte("same"), nil)
	if bytes.Equal(a, b) {
		t.Fatal("nonce reused")
	}
}
