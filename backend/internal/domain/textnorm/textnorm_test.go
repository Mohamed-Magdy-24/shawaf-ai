package textnorm

import "testing"

func TestNFCUnifiesDecomposedAndPrecomposed(t *testing.T) {
	decomposed := "Cafe\u0301" // e + combining acute
	precomposed := "Café"
	if NFC(decomposed) != NFC(precomposed) {
		t.Fatalf("NFC forms differ: %q vs %q", NFC(decomposed), NFC(precomposed))
	}
	if Key("  CAFÉ ") != Key(decomposed) {
		t.Fatal("Key must trim, NFC and case-fold")
	}
}
