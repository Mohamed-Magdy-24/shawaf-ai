package httpapi

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type importSpy struct {
	employeeSpy
	embeddings int
	listErr    error
}

func (s *importSpy) RegisterEmployee(_ context.Context, _ *ports.Employee, emb []byte, _ string) error {
	s.saved++
	if len(emb) > 0 {
		s.embeddings++
	}
	return nil
}
func (s *importSpy) GetEmployees(context.Context, string) ([]*ports.Employee, error) {
	return nil, s.listErr
}

func importRequest(csv string) *http.Request {
	return httptest.NewRequest(http.MethodPost, "/x", strings.NewReader(csv))
}

func TestImportCommitStoresNoFakeEmbeddings(t *testing.T) {
	spy := &importSpy{}
	s := &Server{employeePort: spy}
	rec := httptest.NewRecorder()
	s.handleSiteEmployeesImport(rec, importRequest("employee_id,full_name\nE-1,Ann One\nE-2,Bob Two\n"), idTestSite, "commit")
	if rec.Code != http.StatusOK || spy.saved != 2 {
		t.Fatalf("expected 2 saved, got %d (%d) %s", spy.saved, rec.Code, rec.Body.String())
	}
	if spy.embeddings != 0 {
		t.Fatal("import must not generate placeholder face embeddings")
	}
}

func TestImportRejectsInvalidIDsAndTooManyRows(t *testing.T) {
	spy := &importSpy{}
	s := &Server{employeePort: spy}
	rec := httptest.NewRecorder()
	s.handleSiteEmployeesImport(rec, importRequest("employee_id,full_name\n../../x,Evil\nOK-1,Fine\n"), idTestSite, "commit")
	if spy.saved != 1 {
		t.Fatalf("only the valid row may be saved, saved=%d body=%s", spy.saved, rec.Body.String())
	}

	var b strings.Builder
	b.WriteString("employee_id,full_name\n")
	for i := 0; i <= maxImportRows; i++ {
		fmt.Fprintf(&b, "E%d,Person %d\n", i, i)
	}
	spy2 := &importSpy{}
	s2 := &Server{employeePort: spy2}
	rec = httptest.NewRecorder()
	s2.handleSiteEmployeesImport(rec, importRequest(b.String()), idTestSite, "commit")
	if rec.Code != http.StatusRequestEntityTooLarge || spy2.saved != 0 {
		t.Fatalf("expected 413 and nothing saved, got %d saved=%d", rec.Code, spy2.saved)
	}
}

func TestImportRejectsOversizedBody(t *testing.T) {
	spy := &importSpy{}
	s := &Server{employeePort: spy}
	rec := httptest.NewRecorder()
	big := "employee_id,full_name\n" + strings.Repeat("A", maxImportBytes+10)
	s.handleSiteEmployeesImport(rec, importRequest(big), idTestSite, "preview")
	if rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("expected 413, got %d", rec.Code)
	}
}

// If the existing-employee check fails, the import must stop. Treating it as "no conflicts"
// would let the commit overwrite people who already exist.
func TestImportStopsWhenExistingCheckFails(t *testing.T) {
	spy := &importSpy{listErr: errors.New("db down")}
	s := &Server{employeePort: spy}
	rec := httptest.NewRecorder()
	s.handleSiteEmployeesImport(rec, importRequest("employee_id,full_name\nE-1,Ann One\n"), idTestSite, "commit")
	if rec.Code != http.StatusInternalServerError || spy.saved != 0 {
		t.Fatalf("expected 500 and nothing saved, got %d saved=%d", rec.Code, spy.saved)
	}
}
