package accounts

import "testing"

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
