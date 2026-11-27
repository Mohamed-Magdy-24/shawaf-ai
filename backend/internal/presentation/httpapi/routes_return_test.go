package httpapi

import (
	"os"
	"strings"
	"testing"
)

// A handler call in the route switch that is not followed by `return` falls through to
// http.NotFound, which then appends "404 page not found" to a 200 JSON answer and breaks
// every client that parses it. Guard every one-line handler call in routes.go.
func TestRouteSwitchHandlersAlwaysReturn(t *testing.T) {
	src, err := os.ReadFile("routes.go")
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(string(src), "\n")
	for i, l := range lines {
		tl := strings.TrimSpace(l)
		if strings.HasPrefix(tl, "withSiteAuth(func(w http.ResponseWriter, r *http.Request) {") && strings.HasSuffix(tl, "})(w, r)") {
			if i+1 >= len(lines) || strings.TrimSpace(lines[i+1]) != "return" {
				t.Errorf("routes.go line %d: handler call is not followed by return", i+1)
			}
		}
	}
}
