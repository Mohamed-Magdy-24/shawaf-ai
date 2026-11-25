package ports

import (
	"context"
	"time"
)

type EmployeePhotoMeta struct {
	ID, MimeType  string
	ByteSize      int
	Width, Height int
	CreatedAt     time.Time
}

type EmployeeViolationRow struct {
	ID, Type, CameraID, CameraName, Status string
	CreatedAt                              time.Time
	HasClip                                bool
	IncidentID                             *string
}

type EmployeeAuditRow struct {
	Action, Actor, Detail string
	At                    time.Time
}

type EmployeeProfileRecord struct {
	FullName, Department, SourceType string
	IsActive                         bool
	CreatedAt                        time.Time
	Photos                           []EmployeePhotoMeta
	Violations                       []EmployeeViolationRow
	Audit                            []EmployeeAuditRow
}

// PhotoItem is one photo prepared by the caller (validated, hashed and sealed).
type PhotoItem struct {
	Name          string
	PreReason     string // non-empty when the file was already rejected before storage
	ID, Mime      string
	Hash          string
	Sealed        []byte
	ByteSize      int
	Width, Height int
}

type PhotoOutcome struct {
	Name, Reason, ID string
	OK               bool
}

// EmployeeProfileStore reads and edits one employee inside a site's tenant scope.
type EmployeeProfileStore interface {
	// GetEmployeeProfile returns ErrNotFound for an unknown employee. Audit is read only when withAudit is set.
	GetEmployeeProfile(ctx context.Context, siteID, empID string, violationLimit int, withAudit bool) (EmployeeProfileRecord, error)
	// AddEmployeePhotos stores the items in order, enforcing the per-employee limit and duplicate check
	// under a row lock. It returns ErrNotFound for an unknown employee.
	AddEmployeePhotos(ctx context.Context, siteID, empID, actor string, maxPhotos int, items []PhotoItem) ([]PhotoOutcome, error)
	// AddFirstEmployeePhoto stores a photo sent together with a new employee.
	AddFirstEmployeePhoto(ctx context.Context, siteID, empID, actor string, it PhotoItem) error
	UpdateEmployee(ctx context.Context, siteID, empID, fullName, department, actor string) error
	DeleteEmployee(ctx context.Context, siteID, empID, actor string) error
	// OpenEmployeePhoto reads one sealed photo, decrypts it with open and records a PHOTO_VIEWED audit row in the same transaction.
	OpenEmployeePhoto(ctx context.Context, siteID, empID, photoID, actor string, open func(sealed []byte) ([]byte, error)) (plain []byte, mime string, err error)
	DeleteEmployeePhoto(ctx context.Context, siteID, empID, photoID, actor string) error
	// PhotoCounts returns the photo count and first photo id per employee of the site.
	PhotoCounts(ctx context.Context, siteID string) (map[string]EmployeePhotoCount, error)
	// ActiveEmployeeName returns the name of an active employee, or "" when unknown.
	ActiveEmployeeName(ctx context.Context, siteID, empID string) string
	// EmployeeName returns the stored name (active or not), or "" when unknown.
	EmployeeName(ctx context.Context, siteID, empID string) string
	// ListGalleryPhotos returns the sealed photos (and sealed embeddings) of active employees.
	ListGalleryPhotos(ctx context.Context, siteID string) ([]GalleryPhoto, error)
	SaveEmbedding(ctx context.Context, siteID, photoID string, sealedEmbedding []byte) error
}

type EmployeePhotoCount struct {
	Count   int
	FirstID string
}

type GalleryPhoto struct {
	ID, EmployeeID    string
	Sealed, Embedding []byte
}
