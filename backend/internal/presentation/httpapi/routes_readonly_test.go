package httpapi

import (
	"net/http"
	"testing"
)

func TestReadOnlySiteResourcesRefuseWriteMethods(t *testing.T) {
	for _, res := range [][2]string{{"analytics", "daily"}, {"dashboard", "metrics"}, {"trends", ""}, {"presence", ""}, {"events", "export"}, {"events", ""}, {"employees", "export"}, {"camera-uptime", ""}} {
		for _, m := range []string{http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete} {
			if methodAllowedForSiteResource(res[0], res[1], m) {
				t.Errorf("%s/%s allowed %s", res[0], res[1], m)
			}
		}
		for _, m := range []string{http.MethodGet, http.MethodHead} {
			if !methodAllowedForSiteResource(res[0], res[1], m) {
				t.Errorf("%s/%s must allow %s", res[0], res[1], m)
			}
		}
	}
	// resources that take writes stay open to them
	for _, res := range [][2]string{{"cameras", ""}, {"employees", ""}, {"shifts", ""}, {"violations", ""}} {
		if !methodAllowedForSiteResource(res[0], res[1], http.MethodPost) {
			t.Errorf("%s must still accept POST", res[0])
		}
	}
}
