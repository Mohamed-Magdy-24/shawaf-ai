package ports

import "testing"

func TestCleanFramePath(t *testing.T) {
	cases := map[string]string{
		"site/2026/a.jpg": "site/2026/a" + CleanFrameSuffix,
		"site/v.d/a":      "site/v.d/a" + CleanFrameSuffix,
		"a.b.jpg":         "a.b" + CleanFrameSuffix,
		"":                "",
	}
	for in, want := range cases {
		if got := CleanFramePath(in); got != want {
			t.Errorf("CleanFramePath(%q) = %q, want %q", in, got, want)
		}
	}
}
