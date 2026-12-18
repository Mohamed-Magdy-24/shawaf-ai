package httpapi

import (
	"context"
	"encoding/base64"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/textnorm"
)

const (
	maxImportBytes = 2 << 20
	maxImportRows  = 5000
)

type presenceCacheEntry struct {
	presence  []*ports.EmployeePresenceRecord
	timestamp time.Time
}

const (
	presenceCacheTTL = 500 * time.Millisecond
	presenceCacheMax = 256
)

var (
	presenceCacheMu sync.RWMutex
	presenceCache   = make(map[string]presenceCacheEntry)
)

// storePresence caches a result and drops expired entries so the map cannot grow without bound.
func storePresence(siteID string, presence []*ports.EmployeePresenceRecord) {
	now := time.Now()
	presenceCacheMu.Lock()
	defer presenceCacheMu.Unlock()
	if len(presenceCache) >= presenceCacheMax {
		for k, v := range presenceCache {
			if now.Sub(v.timestamp) >= presenceCacheTTL {
				delete(presenceCache, k)
			}
		}
		if len(presenceCache) >= presenceCacheMax {
			presenceCache = make(map[string]presenceCacheEntry)
		}
	}
	presenceCache[siteID] = presenceCacheEntry{presence: presence, timestamp: now}
}

// InvalidatePresenceCache purges cached presence data for a site
func InvalidatePresenceCache(siteID string) {
	presenceCacheMu.Lock()
	delete(presenceCache, siteID)
	presenceCacheMu.Unlock()
}

func (s *Server) handleSiteEmployees(w http.ResponseWriter, r *http.Request, siteID string) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		defer InvalidatePresenceCache(siteID)
	}
	if s.employeePort == nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]interface{}{
			"error":          "FEATURE_BLOCKED_BY_GOVERNANCE",
			"detail":         ports.ErrFeatureBlockedByGovernance.Error(),
			"spk_references": []string{"SPK-01", "SPK-04", "DEC-06"},
		})
		return
	}

	if r.Method == http.MethodGet {
		employees, err := s.employeePort.GetEmployees(r.Context(), siteID)
		if err != nil {
			s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
			return
		}
		if employees == nil {
			employees = []*ports.Employee{}
		}
		s.attachPhotoHandles(r, siteID, employees)
		s.writeJSON(w, http.StatusOK, map[string]interface{}{"employees": employees})
		return
	}

	if r.Method == http.MethodPost {
		var empID, fullName, department, sourceType string
		var photoBytes []byte
		contentType := r.Header.Get("Content-Type")

		if strings.HasPrefix(contentType, "multipart/form-data") {
			if err := r.ParseMultipartForm(10 << 20); err != nil {
				http.Error(w, `{"error":"failed to parse multipart form"}`, http.StatusBadRequest)
				return
			}
			empID = r.FormValue("employee_id")
			fullName = r.FormValue("full_name")
			department = r.FormValue("department")
			sourceType = r.FormValue("source_type")

			file, _, err := r.FormFile("photo")
			if err == nil {
				defer file.Close()
				photoBytes, _ = io.ReadAll(file)
			}
		} else {
			var req struct {
				EmployeeID  string `json:"employee_id"`
				FullName    string `json:"full_name"`
				Department  string `json:"department"`
				SourceType  string `json:"source_type"`
				PhotoBase64 string `json:"photo_base64"`
			}
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				http.Error(w, `{"error":"invalid json body"}`, http.StatusBadRequest)
				return
			}
			empID = req.EmployeeID
			fullName = req.FullName
			department = req.Department
			sourceType = req.SourceType
			if req.PhotoBase64 != "" {
				photoBytes, _ = base64.StdEncoding.DecodeString(req.PhotoBase64)
			}
		}

		fullName = textnorm.NFC(fullName)
		department = textnorm.NFC(department)
		if hasControlChars(fullName) || hasControlChars(department) {
			s.writeError(w, http.StatusBadRequest, "INVALID_TEXT", "Names and departments cannot contain line breaks or control characters.", nil)
			return
		}
		if !accounts.ValidUsername(empID) || fullName == "" || len(fullName) > 128 {
			http.Error(w, `{"error":"employee_id and full_name are required"}`, http.StatusBadRequest)
			return
		}

		if len(photoBytes) > 0 {
			if len(photoBytes) > 5<<20 {
				s.writeError(w, http.StatusRequestEntityTooLarge, "PHOTO_TOO_LARGE", "Photo must be 5 MB or smaller", nil)
				return
			}
			if ct := http.DetectContentType(photoBytes); ct != "image/jpeg" && ct != "image/png" {
				s.writeError(w, http.StatusBadRequest, "INVALID_PHOTO", "Photo must be a JPEG or PNG image", nil)
				return
			}
		}

		emp := &ports.Employee{
			SiteID:     siteID,
			EmployeeID: empID,
			FullName:   fullName,
			Department: department,
			SourceType: sourceType,
			IsActive:   true,
		}

		if err := s.createEmployee(r.Context(), emp); err != nil {
			if errors.Is(err, ports.ErrEmployeeExists) {
				s.writeError(w, http.StatusConflict, "EMPLOYEE_EXISTS", "An employee with this ID already exists at this site. Edit the existing employee instead.", nil)
				return
			}
			s.fail(w, http.StatusInternalServerError, "Employee could not be saved.", err)
			return
		}

		if len(photoBytes) > 0 {
			if cl := requestClaims(r); cl != nil {
				if err := s.sealFirstPhoto(r, siteID, empID, photoBytes, cl.UserID); err != nil {
					s.fail(w, http.StatusInternalServerError, "Employee saved, but the photo could not be stored securely.", err)
					return
				}
			}
		}
		s.writeJSON(w, http.StatusCreated, map[string]interface{}{
			"ok":       true,
			"employee": emp,
		})
		return
	}

	http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
}

func (s *Server) handleEmployeesImportTemplate(w http.ResponseWriter, r *http.Request, siteID string) {
	w.Header().Set("Content-Type", "text/csv")
	w.Header().Set("Content-Disposition", `attachment; filename="shawaf_employee_import_template.csv"`)
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte("employee_id,full_name,department,role\nEMP-101,Ahmed Ali,OPERATIONS,OPERATOR\nEMP-102,Tarek Mostafa,SECURITY,OFFICER\n"))
}

func (s *Server) handleSiteEmployeesImport(w http.ResponseWriter, r *http.Request, siteID string, action string) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		defer InvalidatePresenceCache(siteID)
	}
	if s.employeePort == nil {
		http.Error(w, `{"error":"employee registry port not configured"}`, http.StatusServiceUnavailable)
		return
	}
	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	bodyBytes, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxImportBytes))
	if err != nil {
		s.writeError(w, http.StatusRequestEntityTooLarge, "IMPORT_TOO_LARGE", "The import file must be 2 MB or smaller.", nil)
		return
	}

	type ParsedRow struct {
		RowNumber  int    `json:"row_number"`
		EmployeeID string `json:"employee_id"`
		FullName   string `json:"full_name"`
		Department string `json:"department"`
		Role       string `json:"role"`
	}

	type InvalidRow struct {
		RowNumber int    `json:"row_number"`
		Field     string `json:"field"`
		Reason    string `json:"reason"`
	}

	var rows []ParsedRow
	var headers []string

	// Attempt JSON array decode first
	var jsonRecords []struct {
		EmployeeID string `json:"employee_id"`
		FullName   string `json:"full_name"`
		Department string `json:"department"`
		Role       string `json:"role"`
	}

	if err := json.Unmarshal(bodyBytes, &jsonRecords); err == nil && len(jsonRecords) > 0 {
		headers = []string{"employee_id", "full_name", "department", "role"}
		for i, rec := range jsonRecords {
			dept := textnorm.NFC(rec.Department)
			if dept == "" {
				dept = domain.DepartmentNotSet
			}
			role := rec.Role
			if role == "" {
				role = "WORKER"
			}
			rows = append(rows, ParsedRow{
				RowNumber:  i + 1,
				EmployeeID: strings.TrimSpace(rec.EmployeeID),
				FullName:   textnorm.NFC(rec.FullName),
				Department: dept,
				Role:       role,
			})
		}
	} else {
		// Attempt CSV parsing
		reader := csv.NewReader(strings.NewReader(string(bodyBytes)))
		records, err := reader.ReadAll()
		if err != nil {
			s.fail(w, http.StatusBadRequest, "The submitted data is not valid.", err)
			return
		}
		if len(records) > 0 {
			start := 0
			if len(records[0]) > 0 && strings.EqualFold(strings.TrimSpace(records[0][0]), "employee_id") {
				headers = records[0]
				start = 1
			}
			for i, record := range records[start:] {
				if len(record) == 0 {
					continue
				}
				empID := strings.TrimSpace(record[0])
				fullName := ""
				if len(record) > 1 {
					fullName = textnorm.NFC(record[1])
				}
				dept := domain.DepartmentNotSet
				if len(record) > 2 && strings.TrimSpace(record[2]) != "" {
					dept = textnorm.NFC(record[2])
				}
				role := "WORKER"
				if len(record) > 3 && strings.TrimSpace(record[3]) != "" {
					role = strings.TrimSpace(record[3])
				}
				rows = append(rows, ParsedRow{
					RowNumber:  i + start + 1,
					EmployeeID: empID,
					FullName:   fullName,
					Department: dept,
					Role:       role,
				})
			}
		}
	}

	if len(rows) > maxImportRows {
		s.writeError(w, http.StatusRequestEntityTooLarge, "IMPORT_TOO_MANY_ROWS",
			fmt.Sprintf("An import can hold at most %d rows.", maxImportRows), nil)
		return
	}

	// Fetch existing DB employees for conflict checking. If this fails the import must stop:
	// guessing "no conflicts" would let the commit overwrite existing people.
	existingMap := make(map[string]bool)
	existingEmps, err := s.employeePort.GetEmployees(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The existing employees could not be checked.", err)
		return
	}
	for _, e := range existingEmps {
		existingMap[e.EmployeeID] = true
	}

	seenIDs := make(map[string]bool)
	var invalidRows []InvalidRow
	var validRows []ParsedRow
	duplicateInFile := 0
	conflictInDB := 0

	for _, row := range rows {
		if row.EmployeeID == "" {
			invalidRows = append(invalidRows, InvalidRow{
				RowNumber: row.RowNumber,
				Field:     "employee_id",
				Reason:    "MISSING_REQUIRED",
			})
			continue
		}
		if !accounts.ValidUsername(row.EmployeeID) {
			invalidRows = append(invalidRows, InvalidRow{
				RowNumber: row.RowNumber,
				Field:     "employee_id",
				Reason:    "INVALID_FORMAT",
			})
			continue
		}
		if hasControlChars(row.FullName) || hasControlChars(row.Department) || hasControlChars(row.Role) {
			invalidRows = append(invalidRows, InvalidRow{RowNumber: row.RowNumber, Field: "full_name", Reason: "INVALID_FORMAT"})
			continue
		}
		if len(row.FullName) > 128 || len(row.Department) > 64 || len(row.Role) > 64 {
			invalidRows = append(invalidRows, InvalidRow{
				RowNumber: row.RowNumber,
				Field:     "full_name",
				Reason:    "TOO_LONG",
			})
			continue
		}
		if row.FullName == "" {
			invalidRows = append(invalidRows, InvalidRow{
				RowNumber: row.RowNumber,
				Field:     "full_name",
				Reason:    "MISSING_REQUIRED",
			})
			continue
		}
		if seenIDs[row.EmployeeID] {
			duplicateInFile++
			invalidRows = append(invalidRows, InvalidRow{
				RowNumber: row.RowNumber,
				Field:     "employee_id",
				Reason:    "DUPLICATE_IN_FILE",
			})
			continue
		}
		seenIDs[row.EmployeeID] = true

		if existingMap[row.EmployeeID] {
			conflictInDB++
			continue
		}
		validRows = append(validRows, row)
	}

	if action == "preview" {
		sampleLimit := 5
		if len(rows) < sampleLimit {
			sampleLimit = len(rows)
		}
		sampleRows := rows[:sampleLimit]

		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"data": map[string]interface{}{
				"detected_headers": headers,
				"sample_rows":      sampleRows,
				"validation_summary": map[string]interface{}{
					"total_rows":              len(rows),
					"valid_new_count":         len(validRows),
					"duplicate_in_file_count": duplicateInFile,
					"conflict_in_db_count":    conflictInDB,
					"invalid_rows":            invalidRows,
				},
			},
		})
		return
	}

	// Commit action
	created := 0
	failed := 0
	for _, row := range validRows {
		emp := &ports.Employee{
			SiteID:     siteID,
			EmployeeID: row.EmployeeID,
			FullName:   row.FullName,
			Department: row.Department,
			SourceType: "CSV_IMPORT",
			IsActive:   true,
		}
		if err := s.employeePort.RegisterEmployee(r.Context(), emp, nil, ""); err != nil {
			failed++
		} else {
			created++
		}
	}

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"data": map[string]interface{}{
			"created":           created,
			"skipped_conflicts": conflictInDB,
			"failed":            failed + len(invalidRows),
		},
		"imported": created,
	})
}

func (s *Server) handleSitePresence(w http.ResponseWriter, r *http.Request, siteID string) {
	if s.employeePort == nil {
		http.Error(w, `{"error":"employee registry port not configured"}`, http.StatusServiceUnavailable)
		return
	}

	presenceCacheMu.RLock()
	if cached, ok := presenceCache[siteID]; ok && time.Since(cached.timestamp) < presenceCacheTTL {
		presenceCacheMu.RUnlock()
		s.writeJSON(w, http.StatusOK, map[string]interface{}{
			"site_id":       siteID,
			"total_present": len(cached.presence),
			"presence":      cached.presence,
		})
		return
	}
	presenceCacheMu.RUnlock()

	presence, err := s.employeePort.GetEmployeePresence(r.Context(), siteID)
	if err != nil {
		s.fail(w, http.StatusInternalServerError, "The request could not be completed.", err)
		return
	}
	if presence == nil {
		presence = []*ports.EmployeePresenceRecord{}
	}

	storePresence(siteID, presence)

	s.writeJSON(w, http.StatusOK, map[string]interface{}{
		"site_id":       siteID,
		"total_present": len(presence),
		"presence":      presence,
	})
}

// handleSiteEmbeddings is intentionally not implemented: face recognition is not built, so no real
// embeddings exist and the system must not export placeholder biometric data.
func (s *Server) handleSiteEmbeddings(w http.ResponseWriter, r *http.Request, siteID string) {
	s.writeError(w, http.StatusNotImplemented, "NOT_IMPLEMENTED",
		"Face matching is not built yet, so there are no embeddings to export.", nil)
}

// createEmployee inserts a new employee and refuses an existing id. Stores without an atomic create
// fall back to a read-then-write check.
func (s *Server) createEmployee(ctx context.Context, emp *ports.Employee) error {
	if c, ok := s.employeePort.(ports.EmployeeCreator); ok {
		return c.CreateEmployee(ctx, emp)
	}
	if existing, err := s.employeePort.GetEmployee(ctx, emp.SiteID, emp.EmployeeID); err == nil && existing != nil {
		return ports.ErrEmployeeExists
	}
	return s.employeePort.RegisterEmployee(ctx, emp, nil, "")
}

// hasControlChars reports line breaks, tabs and other control characters. They break lists, filters and exports.
func hasControlChars(v string) bool {
	for _, r := range v {
		if r < 0x20 || r == 0x7f {
			return true
		}
	}
	return false
}
