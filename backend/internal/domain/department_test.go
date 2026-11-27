package domain

import (
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A person nobody assigned to a department must show "Not set", never an invented department.
func TestNoInventedDepartmentDefaults(t *testing.T) {
	if DepartmentNotSet == "" {
		t.Fatal("DepartmentNotSet must say something")
	}
	root := ".."
	_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(p, ".go") || strings.HasSuffix(p, "_test.go") {
			return nil
		}
		b, _ := os.ReadFile(p)
		for _, bad := range []string{`dept = "OPERATIONS"`, `dept := "OPERATIONS"`, `Department:          "Operations"`, `"Unassigned / General"`} {
			if strings.Contains(string(b), bad) {
				t.Errorf("%s still invents a department: %s", p, bad)
			}
		}
		return nil
	})
}
