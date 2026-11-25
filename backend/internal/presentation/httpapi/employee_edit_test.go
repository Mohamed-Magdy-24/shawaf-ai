package httpapi

import (
	"strings"
	"testing"
)

func TestValidEmployeeEdit(t *testing.T) {
	cases := []struct {
		name, dept string
		ok         bool
	}{
		{"Mohamed Magdy", "Operations", true},
		{"A", "", true},
		{"   ", "Ops", false},
		{"", "Ops", false},
		{strings.Repeat("x", maxEmployeeNameLen), "", true},
		{strings.Repeat("x", maxEmployeeNameLen+1), "", false},
		{"Ok", strings.Repeat("d", maxEmployeeDepartmentLen+1), false},
	}
	for _, c := range cases {
		if got := validEmployeeEdit(c.name, c.dept); got != c.ok {
			t.Errorf("validEmployeeEdit(%q,%q)=%v want %v", c.name, c.dept, got, c.ok)
		}
	}
}
