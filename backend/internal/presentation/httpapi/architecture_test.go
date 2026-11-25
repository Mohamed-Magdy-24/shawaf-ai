package httpapi

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// The presentation layer must not run SQL. Queries live in infrastructure/postgres behind domain/ports.
func TestPresentationHasNoSQLCalls(t *testing.T) {
	sqlCall := regexp.MustCompile(`\.(QueryContext|QueryRowContext|ExecContext|BeginTx|Query|QueryRow|Exec)\(\s*(ctx|r\.Context\(\)|context\.|` + "`" + `|")?`)
	files, _ := filepath.Glob("*.go")
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		for i, line := range strings.Split(string(b), "\n") {
			if strings.Contains(line, "r.URL.Query()") || strings.Contains(line, "URL.Query(") {
				continue
			}
			if sqlCall.MatchString(line) && (strings.Contains(line, "tx.") || strings.Contains(line, "db.") || strings.Contains(line, "pool.")) {
				t.Errorf("%s:%d runs SQL in the presentation layer: move it behind a port", f, i+1)
			}
		}
	}
}
