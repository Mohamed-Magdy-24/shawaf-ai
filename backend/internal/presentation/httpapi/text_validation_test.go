package httpapi

import "testing"

func TestHasControlChars(t *testing.T) {
	for v, want := range map[string]bool{"Safety": false, "Qualit\u00e4t \u0645\u0635\u0646\u0639": false, "A\nB": true, "x\x07": true, "t\tab": true, "del\x7f": true, "": false} {
		if got := hasControlChars(v); got != want {
			t.Errorf("%q: got %v want %v", v, got, want)
		}
	}
}
