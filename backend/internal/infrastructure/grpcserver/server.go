package grpcserver

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"strings"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/grpcserver/pb"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/keepalive"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

// IngestionServer implements the edge ingestion gRPC server
type IngestionServer struct {
	pb.UnimplementedEdgeIngestionServiceServer
	ingestionSvc *application.IngestionService
	grpcServer   *grpc.Server
	listenAddr   string
	sharedToken  string
}

// NewIngestionServer creates a new gRPC ingestion server
func NewIngestionServer(listenAddr string, ingestionSvc *application.IngestionService, sharedToken string) *IngestionServer {
	if listenAddr == "" {
		listenAddr = ":50051"
	}
	return &IngestionServer{
		ingestionSvc: ingestionSvc,
		listenAddr:   listenAddr,
		sharedToken:  sharedToken,
	}
}

const (
	maxMessageBytes     = 1 << 20
	maxHeartbeatStreams = 512
)

// authInterceptor requires the shared worker token on every call, in constant time.
func (s *IngestionServer) authInterceptor(ctx context.Context, req interface{}, _ *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (interface{}, error) {
	md, _ := metadata.FromIncomingContext(ctx)
	token := ""
	if v := md.Get("authorization"); len(v) > 0 {
		token = strings.TrimSpace(strings.TrimPrefix(v[0], "Bearer "))
	}
	if token == "" || subtle.ConstantTimeCompare([]byte(token), []byte(s.sharedToken)) != 1 {
		return nil, status.Error(codes.Unauthenticated, "worker token required")
	}
	return handler(ctx, req)
}

// recoverInterceptor turns a handler panic into an error for that call instead of ending the daemon.
func (s *IngestionServer) recoverInterceptor(ctx context.Context, req interface{}, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (resp interface{}, err error) {
	defer func() {
		if r := recover(); r != nil {
			log.Printf("[gRPC Server] panic in %s recovered", info.FullMethod)
			err = status.Error(codes.Internal, "internal error")
		}
	}()
	return handler(ctx, req)
}

// SubmitEvent handles structured event ingestion from edge AI workers
func (s *IngestionServer) SubmitEvent(ctx context.Context, req *pb.SubmitEventRequest) (*pb.SubmitEventResponse, error) {
	if req.GetSiteId() == "" || req.GetCameraId() == "" {
		return nil, status.Error(codes.InvalidArgument, "site_id and camera_id required")
	}

	occurredAt := time.UnixMilli(req.GetOccurredAtUtcMs()).UTC()
	if req.GetOccurredAtUtcMs() == 0 {
		occurredAt = time.Now().UTC()
	}

	subjectStatus, leadEmployee := parseSubjectStatus(req.GetSubjectStatus())
	metaMap := map[string]interface{}{
		"model_id":          req.GetModelId(),
		"model_version":     req.GetModelVersion(),
		"rule_id":           req.GetRuleId(),
		"rule_version":      req.GetRuleVersion(),
		"snapshot_rel_path": req.GetSnapshotRelPath(),
		"subject_status":    req.GetSubjectStatus(),
	}
	metaBytes, _ := json.Marshal(metaMap)

	appReq := &application.SubmitEventRequest{
		EventID:         req.GetEventId(),
		SiteID:          req.GetSiteId(),
		CameraID:        req.GetCameraId(),
		ZoneID:          req.GetZoneId(),
		EventType:       req.GetEventType(),
		Severity:        domain.Severity(req.GetSeverity()),
		Confidence:      req.GetConfidence(),
		OccurredAt:      occurredAt,
		ModelID:         req.GetModelId(),
		ModelVersion:    req.GetModelVersion(),
		RuleID:          req.GetRuleId(),
		RuleVersion:     req.GetRuleVersion(),
		SnapshotRelPath: req.GetSnapshotRelPath(),
		SubjectStatus:   subjectStatus,
		EmployeeID:      leadEmployee,
		Payload:         metaBytes,
	}

	_, err := s.ingestionSvc.SubmitEvent(ctx, appReq)
	if err != nil {
		if errors.Is(err, domain.ErrDuplicateEvent) {
			log.Printf("[gRPC Server] Event %s from site %s suppressed as duplicate", req.GetEventId(), req.GetSiteId())
			return &pb.SubmitEventResponse{
				Accepted:      false,
				Duplicate:     true,
				StatusMessage: "Duplicate event suppressed",
			}, nil
		}
		if errors.Is(err, application.ErrInvalidEvent) {
			log.Printf("[gRPC Server] Event rejected as invalid: %v", err)
			return &pb.SubmitEventResponse{Accepted: false, StatusMessage: err.Error()}, nil
		}
		// Storage failures are returned as RPC errors so the worker retries; the database
		// error text stays in the server log.
		log.Printf("[gRPC Server] Event could not be stored: %v", err)
		return nil, status.Error(codes.Unavailable, "event could not be stored")
	}

	log.Printf("[gRPC Server] Event %s stored (site %s, camera %s, type %s)", req.GetEventId(), req.GetSiteId(), req.GetCameraId(), req.GetEventType())
	return &pb.SubmitEventResponse{
		Accepted:      true,
		Duplicate:     false,
		StatusMessage: "Accepted",
	}, nil
}

// SendHeartbeat updates camera health records from worker stream monitoring
func (s *IngestionServer) SendHeartbeat(ctx context.Context, req *pb.HeartbeatRequest) (*pb.HeartbeatResponse, error) {
	if len(req.GetCameraStreams()) > maxHeartbeatStreams {
		return nil, status.Error(codes.InvalidArgument, "too many camera streams in one heartbeat")
	}
	failed := 0
	for _, stream := range req.GetCameraStreams() {
		if err := s.ingestionSvc.RecordHeartbeat(
			ctx,
			req.GetSiteId(),
			stream.GetCameraId(),
			stream.GetFpsDecoded(),
			int64(stream.GetDroppedFrames()),
			0.0,
		); err != nil {
			failed++
		}
	}
	if failed > 0 {
		log.Printf("[gRPC Server] Heartbeat: %d of %d camera updates failed", failed, len(req.GetCameraStreams()))
	}
	return &pb.HeartbeatResponse{Ok: failed == 0}, nil
}

// Start begins listening on the configured TCP address
func (s *IngestionServer) Start() error {
	if s.sharedToken == "" {
		return errors.New("worker shared token is required: refusing to serve unauthenticated ingestion")
	}
	lis, err := net.Listen("tcp", s.listenAddr)
	if err != nil {
		return fmt.Errorf("failed to listen on %s: %w", s.listenAddr, err)
	}

	s.grpcServer = grpc.NewServer(
		grpc.ChainUnaryInterceptor(s.recoverInterceptor, s.authInterceptor),
		grpc.MaxRecvMsgSize(maxMessageBytes),
		grpc.MaxConcurrentStreams(128),
		// Workers ping every 10 s so a dead edge connection is noticed quickly. The default
		// policy (5 min minimum) would answer with GOAWAY "too_many_pings".
		grpc.KeepaliveEnforcementPolicy(keepalive.EnforcementPolicy{MinTime: 5 * time.Second, PermitWithoutStream: true}),
	)
	pb.RegisterEdgeIngestionServiceServer(s.grpcServer, s)
	log.Printf("[gRPC Server] Registered EdgeIngestionService and listening on %s", s.listenAddr)

	go func() {
		if err := s.grpcServer.Serve(lis); err != nil && err != grpc.ErrServerStopped {
			log.Printf("[gRPC Server] Error: %v", err)
		}
	}()

	return nil
}

// Stop gracefully shuts down the gRPC server
func (s *IngestionServer) Stop() {
	if s.grpcServer != nil {
		s.grpcServer.GracefulStop()
	}
}

// leadPrefix marks a face-match lead in subject_status: "IDENTIFIED_LEAD|<employee_id>|<score>".
// The generated pb in the repo has no employee field, and the .proto next to it is older than the
// generated code, so the lead rides in this existing string until the proto is regenerated.
// The employee id is only a claim: the store accepts it for an active employee of the site while
// the admin's face-matching switch is on, and drops it otherwise.
const leadPrefix = "IDENTIFIED_LEAD|"

func parseSubjectStatus(raw string) (status, employeeID string) {
	if !strings.HasPrefix(raw, leadPrefix) {
		return raw, ""
	}
	parts := strings.Split(raw, "|")
	if len(parts) < 2 || parts[1] == "" || len(parts[1]) > 100 {
		return "UNKNOWN_PERSON", ""
	}
	return "UNKNOWN_PERSON", parts[1]
}
