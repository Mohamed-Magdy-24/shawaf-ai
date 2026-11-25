package httpapi

import "testing"

func TestValidDateParam(t *testing.T) {
	ok := []string{"", "2026-11-25", "2024-02-29"}
	bad := []string{"2026-13-01", "2026-02-30", "garbage", "2026-11-25' OR '1'='1", "25-11-2026", "2026-11-25T00:00:00Z"}
	for _, v := range ok {
		if !validDateParam(v) {
			t.Errorf("%q should be valid", v)
		}
	}
	for _, v := range bad {
		if validDateParam(v) {
			t.Errorf("%q should be rejected", v)
		}
	}
}
