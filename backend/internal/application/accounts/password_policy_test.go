package accounts

import (
	"context"
	"testing"
)

func TestValidateRejectsLongButGuessablePasswords(t *testing.T) {
	for _, pw := range []string{"12345678901234", "aaaaaaaaaaaaaaaa", "1212121212121212", "abababababababab", "xx-opuser-xx-opuser-9"} {
		if Validate("opuser", pw) == nil {
			t.Errorf("accepted weak password %q", pw)
		}
	}
	for _, pw := range []string{"Strong-Pass-2026-xyz", "correct horse battery staple", "k7#Pq9!vLm2@Wz4x"} {
		if err := Validate("opuser", pw); err != nil {
			t.Errorf("rejected good password %q: %v", pw, err)
		}
	}
}

func TestValidateRejectsCommonBreachedPasswords(t *testing.T) {
	// Long enough and varied enough to pass every other rule — only the
	// deny list stops them. Matching is case-insensitive.
	for _, pw := range []string{"passwordpassword", "PasswordPassword", "welcome1234567", "starwars123456"} {
		if Validate("opuser", pw) == nil {
			t.Errorf("accepted common breached password %q", pw)
		}
	}
	// A passphrase that merely contains a listed word is not an exact match.
	if err := Validate("opuser", "my-starwars123456-fan-99"); err != nil {
		t.Errorf("exact-match deny list must not reject a longer passphrase: %v", err)
	}
}

func TestResetValidatesAgainstTheRealUsername(t *testing.T) {
	Hasher = func(p string) (string, error) { return "h:" + p, nil }
	st := &fakeStore{names: map[string]bool{}}
	// The fake store's account is "operator-1": a password built from it is
	// exactly what the create path rejects, and Reset must reject it too
	// (it previously validated against a placeholder username instead).
	if err := Reset(context.Background(), st, "some-id", "operator-1-2026-xyz!"); err == nil {
		t.Fatal("reset accepted a username-derived password")
	}
	if err := Reset(context.Background(), st, "some-id", "Strong-Pass-2026-xyz"); err != nil {
		t.Fatalf("reset must accept a compliant password: %v", err)
	}
}
