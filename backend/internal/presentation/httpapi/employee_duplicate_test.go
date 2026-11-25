package httpapi

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// dupSpy remembers employee ids. Its GetEmployee finds an id that was saved before.
type dupSpy struct {
	employeeSpy
	ids map[string]bool
}

func (d *dupSpy) RegisterEmployee(_ context.Context, e *ports.Employee, _ []byte, _ string) error {
	d.ids[e.EmployeeID] = true
	d.saved++
	return nil
}
func (d *dupSpy) GetEmployee(_ context.Context, _, id string) (*ports.Employee, error) {
	if d.ids[id] {
		return &ports.Employee{EmployeeID: id}, nil
	}
	return nil, ports.ErrCameraNotFound
}

func TestCreateEmployeeRefusesExistingID(t *testing.T) {
	server := NewServer(nil, nil, nil, nil, nil, "test_jwt_secret_32bytes_min_1234")
	spy := &dupSpy{ids: map[string]bool{}}
	server.employeePort = spy
	post := func() *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		server.handleSiteEmployees(rec, adminReq(http.MethodPost, "/x", map[string]interface{}{
			"employee_id": "emp7", "full_name": "First Name"}), idTestSite)
		return rec
	}
	if rec := post(); rec.Code != http.StatusCreated {
		t.Fatalf("first create must succeed, got %d %s", rec.Code, rec.Body.String())
	}
	rec := post()
	if rec.Code != http.StatusConflict || !contains(rec.Body.String(), "EMPLOYEE_EXISTS") {
		t.Fatalf("duplicate id must return 409 EMPLOYEE_EXISTS, got %d %s", rec.Code, rec.Body.String())
	}
	if spy.saved != 1 {
		t.Fatalf("duplicate must not be written, saved=%d", spy.saved)
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
