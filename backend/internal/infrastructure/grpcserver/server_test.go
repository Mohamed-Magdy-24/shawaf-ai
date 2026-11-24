package grpcserver

import (
	"context"
	"testing"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func callWith(s *IngestionServer, md metadata.MD) error {
	ctx := metadata.NewIncomingContext(context.Background(), md)
	_, err := s.authInterceptor(ctx, nil, &grpc.UnaryServerInfo{}, func(context.Context, interface{}) (interface{}, error) { return "ok", nil })
	return err
}

func TestIngestionRequiresWorkerToken(t *testing.T) {
	s := NewIngestionServer("127.0.0.1:0", nil, "right-token-right-token-right-token")
	for name, md := range map[string]metadata.MD{
		"none":  {},
		"wrong": metadata.Pairs("authorization", "Bearer nope"),
		"empty": metadata.Pairs("authorization", "Bearer "),
	} {
		if status.Code(callWith(s, md)) != codes.Unauthenticated {
			t.Errorf("%s: must be unauthenticated", name)
		}
	}
	if err := callWith(s, metadata.Pairs("authorization", "Bearer right-token-right-token-right-token")); err != nil {
		t.Fatalf("valid token rejected: %v", err)
	}
}

func TestIngestionRefusesToStartWithoutToken(t *testing.T) {
	if err := NewIngestionServer("127.0.0.1:0", nil, "").Start(); err == nil {
		t.Fatal("an ingestion server without a token must not start")
	}
}

func TestPanicIsContained(t *testing.T) {
	s := NewIngestionServer("127.0.0.1:0", nil, "t")
	_, err := s.recoverInterceptor(context.Background(), nil, &grpc.UnaryServerInfo{FullMethod: "/x"},
		func(context.Context, interface{}) (interface{}, error) { panic("boom") })
	if status.Code(err) != codes.Internal {
		t.Fatalf("expected Internal, got %v", err)
	}
}
