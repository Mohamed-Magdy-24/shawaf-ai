package crypto

import (
	"strings"
	"testing"
)

func TestPersonEmbeddingCiphertext(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", strings.Repeat("k", 32))
	raw := "[0.125,-0.5,0.875]"
	enc, e := EncryptPersonEmbedding(raw)
	if e != nil || strings.Contains(enc, "0.125") || !strings.HasPrefix(enc, PersonEmbeddingPrefix) {
		t.Fatal("not encrypted")
	}
	out, e := DecryptPersonEmbedding(enc)
	if e != nil || out != raw {
		t.Fatal("roundtrip")
	}
	t.Setenv("EDGED_ENCRYPTION_KEY", strings.Repeat("x", 32))
	if _, e = DecryptPersonEmbedding(enc); e == nil {
		t.Fatal("wrong key accepted")
	}
	if _, e = DecryptPersonEmbedding(raw); e == nil {
		t.Fatal("plaintext accepted")
	}
	// A camera ciphertext is not a person embedding, and vice versa: the
	// two prefixes keep the credential stores unusable for one another.
	cam, e := EncryptCameraURL("rtsp://u:p@10.0.0.1/live")
	if e != nil {
		t.Fatal(e)
	}
	if _, e = DecryptPersonEmbedding(cam); e == nil {
		t.Fatal("camera ciphertext accepted as embedding")
	}
	if _, e = DecryptCameraURL(enc); e == nil {
		t.Fatal("embedding ciphertext accepted as camera URL")
	}
}

func TestPersonEmbeddingRequiresKey(t *testing.T) {
	t.Setenv("EDGED_ENCRYPTION_KEY", "short")
	if _, e := EncryptPersonEmbedding("[0.1]"); e == nil {
		t.Fatal("short key accepted")
	}
	if _, e := DecryptPersonEmbedding(PersonEmbeddingPrefix + "abcd"); e == nil {
		t.Fatal("short key accepted on decrypt")
	}
}
