package httpapi

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/uuid"
	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/domain/safety"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/go2rtc"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/governance"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/photovault"
	"github.com/industrial-ai/surveillance/backend/internal/presentation/ws"
)

// Server coordinates HTTP REST endpoints, security middleware, and WebSocket upgrade
type Server struct {
	accountStore      ports.AccountStore
	violationAgg      ports.ViolationAggregator
	dbConfigured      bool
	identityStore     ports.IdentitySettingsStore
	sessions          ports.OperatorSessionStore
	credentials       ports.CredentialStore
	siteStore         ports.SiteStore
	audit             ports.AuditStore
	auditReader       ports.AuditReader
	analytics         ports.AnalyticsStore
	cameraAdmin       ports.CameraAdminStore
	persons           ports.PersonProfileStore
	personRegistry    ports.PersonRegistryStore
	personTracking    ports.PersonTrackingStore
	personRoles       ports.PersonRoleStore
	employees         ports.EmployeeProfileStore
	incidents         ports.IncidentStore
	zoneActivity      ports.ZoneActivityStore
	production        ports.ProductionStore
	floorPlan         ports.ZoneV2Store
	learning          ports.LearningStore
	learningLoop      ports.LearningLoopStore
	teaching          ports.TeachingStore
	shifts            ports.ShiftStore
	retention         ports.RetentionStore
	heatmaps          ports.HeatmapStore
	gates             ports.GateStore
	areas             ports.AreaStore
	trends            ports.TrendStore
	charts            ports.ChartStore
	safety            ports.SafetyStore
	capsOnce          sync.Once
	caps              *safety.Capabilities
	responseStats     ports.ResponseStatsStore
	uptime            ports.HeartbeatUptimeStore
	violations        ports.ViolationStore
	feedback          ports.FeedbackStore
	cleaner           ports.EvidenceCleaner
	repo              domain.EventRepository
	cameraPort        ports.CameraRegistryPort
	nvrPort           ports.NVRRegistryPort
	employeePort      ports.EmployeeRegistryPort
	streamGateway     ports.StreamGatewayPort
	identityReader    ports.AttendanceEmployeeReader
	photoFetcher      ports.BiometricPhotoFetcher
	ingestionSvc      *application.IngestionService
	go2rtcProxy       *go2rtc.Proxy
	wsHub             *ws.Hub
	mediaTickets      *mediaTicketStore
	mediaTicketsOnce  sync.Once
	jwtSecret         []byte
	tokenSigningKey   []byte
	sharedToken       string
	encryptionKey     string
	evidenceDir       string
	startTime         time.Time
	auditFailureCount uint64
	vaultOnce         sync.Once
	vault             *photovault.Vault
	vaultErr          error
}

// SetPorts binds hexagonal ports for cameras, video gateway, and governance identity adapters
func (s *Server) SetPorts(cam ports.CameraRegistryPort, stream ports.StreamGatewayPort, idReader ports.AttendanceEmployeeReader, photo ports.BiometricPhotoFetcher) {
	s.cameraPort = cam
	s.streamGateway = stream
	s.identityReader = idReader
	s.photoFetcher = photo
	if np, ok := cam.(ports.NVRRegistryPort); ok {
		s.nvrPort = np
	}
	if ep, ok := cam.(ports.EmployeeRegistryPort); ok {
		s.employeePort = ep
	}
}

// SetEncryptionKey configures secret for AES-256-GCM RTSP password storage
func (s *Server) SetEncryptionKey(key string) {
	if key != "" {
		s.encryptionKey = key
	}
}

// SetEvidenceDir sets storage directory for employee photos and alert snapshots
func (s *Server) SetEvidenceDir(dir string) {
	if dir != "" {
		s.evidenceDir = dir
	}
}

// SetTokenSigningKey sets the dedicated operator token signing key
func (s *Server) SetTokenSigningKey(key string) {
	if key != "" {
		s.tokenSigningKey = []byte(key)
	}
}

// SetWorkerSharedToken configures the authorized secret token for edge AI worker ingestion
func (s *Server) SetWorkerSharedToken(token string) {
	if token != "" {
		s.sharedToken = token
	}
}

// NewServer initializes the HTTP API Server
func NewServer(
	db *sql.DB,
	repo domain.EventRepository,
	ingestionSvc *application.IngestionService,
	go2rtcProxy *go2rtc.Proxy,
	wsHub *ws.Hub,
	jwtSecret string,
) *Server {
	if jwtSecret == "" {
		jwtSecret = os.Getenv("EDGED_JWT_SECRET")
	}
	tokenSigningKey := os.Getenv("EDGED_TOKEN_SIGNING_KEY")
	if tokenSigningKey == "" {
		tokenSigningKey = os.Getenv("TOKEN_SIGNING_KEY")
	}
	if tokenSigningKey == "" {
		// Never a guessable default. config.Load requires the key in real deployments; an unset key
		// here (tests only) gets a random per-process key, so tokens cannot be forged from source code.
		buf := make([]byte, 32)
		if _, err := rand.Read(buf); err != nil {
			panic("no secure random source for the token signing key: " + err.Error())
		}
		tokenSigningKey = hex.EncodeToString(buf)
	}
	sharedToken := os.Getenv("EDGE_SERVICE_TOKEN")
	if sharedToken == "" {
		sharedToken = os.Getenv("EDGED_WORKER_SHARED_TOKEN")
	}
	if sharedToken == "" {
		sharedToken = os.Getenv("WORKER_TOKEN")
	}
	encKey := os.Getenv("EDGED_ENCRYPTION_KEY")
	evDir := os.Getenv("EDGED_EVIDENCE_DIR")
	if evDir == "" {
		evDir = "/var/lib/surveillance/evidence"
	}
	s := &Server{
		dbConfigured:    db != nil,
		repo:            repo,
		ingestionSvc:    ingestionSvc,
		go2rtcProxy:     go2rtcProxy,
		wsHub:           wsHub,
		mediaTickets:    newMediaTicketStore(),
		jwtSecret:       []byte(jwtSecret),
		tokenSigningKey: []byte(tokenSigningKey),
		sharedToken:     sharedToken,
		encryptionKey:   encKey,
		evidenceDir:     evDir,
		startTime:       time.Now().UTC(),
	}
	if cp, ok := repo.(ports.CameraRegistryPort); ok {
		s.cameraPort = cp
	}
	if np, ok := repo.(ports.NVRRegistryPort); ok {
		s.nvrPort = np
	}
	if ep, ok := repo.(ports.EmployeeRegistryPort); ok {
		s.employeePort = ep
	}
	if fs, ok := repo.(ports.FeedbackStore); ok {
		s.feedback = fs
	}
	if vs, ok := repo.(ports.ViolationStore); ok {
		s.violations = vs
	}
	if is, ok := repo.(ports.IncidentStore); ok {
		s.incidents = is
	}
	if hm, ok := repo.(ports.HeatmapStore); ok {
		s.heatmaps = hm
	}
	if up, ok := repo.(ports.HeartbeatUptimeStore); ok {
		s.uptime = up
	}
	if rs, ok := repo.(ports.ResponseStatsStore); ok {
		s.responseStats = rs
	}
	if ss, ok := repo.(ports.SafetyStore); ok {
		s.safety = ss
	}
	if cs, ok := repo.(ports.ChartStore); ok {
		s.charts = cs
	}
	if ts, ok := repo.(ports.TrendStore); ok {
		s.trends = ts
	}
	if as, ok := repo.(ports.AreaStore); ok {
		s.areas = as
	}
	if gs, ok := repo.(ports.GateStore); ok {
		s.gates = gs
	}
	if rs, ok := repo.(ports.RetentionStore); ok {
		s.retention = rs
	}
	if ss, ok := repo.(ports.ShiftStore); ok {
		s.shifts = ss
	}
	if za, ok := repo.(ports.ZoneActivityStore); ok {
		s.zoneActivity = za
	}
	if pr, ok := repo.(ports.ProductionStore); ok {
		s.production = pr
	}
	if fp, ok := repo.(ports.ZoneV2Store); ok {
		s.floorPlan = fp
	}
	if ls, ok := repo.(ports.LearningStore); ok {
		s.learning = ls
	}
	if ll, ok := repo.(ports.LearningLoopStore); ok {
		s.learningLoop = ll
	}
	if ts, ok := repo.(ports.TeachingStore); ok {
		s.teaching = ts
	}
	if es, ok := repo.(ports.EmployeeProfileStore); ok {
		s.employees = es
	}
	if ps, ok := repo.(ports.PersonProfileStore); ok {
		s.persons = ps
	}
	if pr, ok := repo.(ports.PersonRegistryStore); ok {
		s.personRegistry = pr
	}
	if pt, ok := repo.(ports.PersonTrackingStore); ok {
		s.personTracking = pt
	}
	if prs, ok := repo.(ports.PersonRoleStore); ok {
		s.personRoles = prs
	}
	if ec, ok := repo.(ports.EvidenceCleaner); ok {
		s.cleaner = ec
	}
	if ca, ok := repo.(ports.CameraAdminStore); ok {
		s.cameraAdmin = ca
	}
	if an, ok := repo.(ports.AnalyticsStore); ok {
		s.analytics = an
	}
	if au, ok := repo.(ports.AuditStore); ok {
		s.audit = au
	}
	if ar, ok := repo.(ports.AuditReader); ok {
		s.auditReader = ar
	}
	if va, ok := repo.(ports.ViolationAggregator); ok {
		s.violationAgg = va
	}
	if ac, ok := repo.(ports.AccountStore); ok {
		s.accountStore = ac
	}
	if st, ok := repo.(ports.SiteStore); ok {
		s.siteStore = st
	}
	if cs, ok := repo.(ports.CredentialStore); ok {
		s.credentials = cs
	}
	if ss, ok := repo.(ports.OperatorSessionStore); ok {
		s.sessions = ss
	}
	if is, ok := repo.(ports.IdentitySettingsStore); ok {
		s.identityStore = is
	}
	s.identityReader = governance.NewBlockedIdentityAdapter()
	s.photoFetcher = governance.NewBlockedIdentityAdapter()
	return s
}

func (s *Server) writeJSON(w http.ResponseWriter, status int, data interface{}) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(data)
}

// writeData writes a single entity response according to the canonical contract: { "data": { ... } }
func (s *Server) writeData(w http.ResponseWriter, status int, data interface{}) {
	s.writeJSON(w, status, map[string]interface{}{
		"data": data,
	})
}

// writeDataList writes a collection response according to the canonical contract: { "data": [ ... ], "meta": { ... } }
// For maximum backward-compatibility with existing integration tests, it also embeds the resourceKey if provided.
func (s *Server) writeDataList(w http.ResponseWriter, status int, resourceKey string, data interface{}, meta map[string]interface{}) {
	if meta == nil {
		meta = map[string]interface{}{}
	}
	resp := map[string]interface{}{
		"data": data,
		"meta": meta,
	}
	if resourceKey != "" {
		resp[resourceKey] = data
	}
	s.writeJSON(w, status, resp)
}

// writeError writes a structured error response according to the canonical contract:
// { "error": { "code": "...", "message": "...", "details": { ... } } }
func (s *Server) writeError(w http.ResponseWriter, status int, code, message string, details map[string]interface{}) {
	if details == nil {
		details = map[string]interface{}{}
	}
	s.writeJSON(w, status, map[string]interface{}{
		"error": map[string]interface{}{
			"code":    code,
			"message": message,
			"details": details,
		},
	})
}

// AuditFailureCount returns the count of failed audit log records
func (s *Server) AuditFailureCount() uint64 {
	return atomic.LoadUint64(&s.auditFailureCount)
}

// LogAuditAction records administrative operations into the immutable platform audit_logs table
func (s *Server) LogAuditAction(ctx context.Context, siteID, userID, action, resource string, details map[string]interface{}) {
	if s.audit == nil {
		return
	}
	detailsJSON, _ := json.Marshal(details)

	var sID, uID *string
	if siteID != "" {
		if _, err := uuid.Parse(siteID); err == nil {
			sID = &siteID
		}
	}

	actorType := "user"
	actorLabel := userID

	if userID != "" && userID != "anonymous" {
		if _, err := uuid.Parse(userID); err == nil {
			uID = &userID
		} else {
			actorType = "system"
			actorLabel = userID
		}
	} else if userID == "" || userID == "anonymous" {
		actorType = "anonymous"
		actorLabel = "anonymous"
	}

	if details != nil {
		if op, ok := details["operator"].(string); ok && op != "" {
			actorLabel = op
		} else if op, ok := details["actor_label"].(string); ok && op != "" {
			actorLabel = op
		}
	}

	if err := s.audit.AppendAudit(ctx, ports.AuditEntry{SiteID: sID, UserID: uID, ActorType: actorType, ActorLabel: actorLabel,
		Action: action, Resource: resource, DetailsJSON: detailsJSON}); err != nil {
		atomic.AddUint64(&s.auditFailureCount, 1)
		log.Printf("[SECURITY_ALERT] [AUDIT_FAILURE] Critical: Failed to record platform audit log (total failures: %d): %v",
			atomic.LoadUint64(&s.auditFailureCount), err)
	}
}

// fail answers with a canonical error that never carries internal error text.
// The real cause goes to the server log under a short reference the operator can quote to IT.
func (s *Server) fail(w http.ResponseWriter, status int, public string, cause error) {
	ref := uuid.NewString()[:8]
	log.Printf("[API_ERROR] ref=%s status=%d public=%q cause=%v", ref, status, public, cause)
	code := "INTERNAL"
	switch {
	case status == http.StatusBadRequest:
		code = "INVALID_ARGUMENT"
	case status >= 500 && status != http.StatusInternalServerError:
		code = "UNAVAILABLE"
	}
	s.writeError(w, status, code, public+" (ref "+ref+")", nil)
}
