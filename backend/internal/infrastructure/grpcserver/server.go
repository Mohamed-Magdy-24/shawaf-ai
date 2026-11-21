package grpcserver

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/grpcserver/pb"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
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

// SubmitEvent handles structured event ingestion from edge AI workers
func (s *IngestionServer) SubmitEvent(ctx context.Context, req *pb.SubmitEventRequest) (*pb.SubmitEventResponse, error) {
	if req.GetSiteId() == "" || req.GetCameraId() == "" {
		return nil, status.Error(codes.InvalidArgument, "site_id and camera_id required")
	}

	occurredAt := time.UnixMilli(req.GetOccurredAtUtcMs()).UTC()
	if req.GetOccurredAtUtcMs() == 0 {
		occurredAt = time.Now().UTC()
	}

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
		SubjectStatus:   req.GetSubjectStatus(),
		Payload:         metaBytes,
	}

	_, err := s.ingestionSvc.SubmitEvent(ctx, appReq)
	if err != nil {
		if errors.Is(err, domain.ErrDuplicateEvent) {
			return &pb.SubmitEventResponse{
				Accepted:      false,
				Duplicate:     true,
				StatusMessage: "Duplicate event suppressed",
			}, nil
		}
		log.Printf("[gRPC Server] Ingestion rejected: %v", err)
		return &pb.SubmitEventResponse{
			Accepted:      false,
			Duplicate:     false,
			StatusMessage: err.Error(),
		}, nil
	}

	return &pb.SubmitEventResponse{
		Accepted:      true,
		Duplicate:     false,
		StatusMessage: "Accepted",
	}, nil
}

// SendHeartbeat updates camera health records from worker stream monitoring
func (s *IngestionServer) SendHeartbeat(ctx context.Context, req *pb.HeartbeatRequest) (*pb.HeartbeatResponse, error) {
	for _, stream := range req.GetCameraStreams() {
		_ = s.ingestionSvc.RecordHeartbeat(
			ctx,
			req.GetSiteId(),
			stream.GetCameraId(),
			stream.GetFpsDecoded(),
			int64(stream.GetDroppedFrames()),
			0.0,
		)
	}
	return &pb.HeartbeatResponse{Ok: true}, nil
}

// Start begins listening on the configured TCP address
func (s *IngestionServer) Start() error {
	lis, err := net.Listen("tcp", s.listenAddr)
	if err != nil {
		return fmt.Errorf("failed to listen on %s: %w", s.listenAddr, err)
	}

	s.grpcServer = grpc.NewServer()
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
