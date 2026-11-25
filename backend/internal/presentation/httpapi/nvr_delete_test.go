package httpapi

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestDeleteNVRRequiresPermission(t *testing.T) {
	s := &Server{}
	w := httptest.NewRecorder()
	r := httptest.NewRequest(http.MethodDelete, "/api/v1/sites/x/nvrs/n1", nil)
	s.handleDeleteNVR(w, r, "x", "n1")
	if w.Code != http.StatusForbidden {
		t.Fatalf("want 403 without claims, got %d", w.Code)
	}
}
