package main

import (
	"context"
	"database/sql"
	"log"
	"net/http"
	"os"
	"os/signal"
	"runtime/debug"
	"strconv"
	"syscall"
	"time"

	_ "github.com/lib/pq"

	"github.com/industrial-ai/surveillance/backend/internal/application"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/config"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/go2rtc"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/governance"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/grpcserver"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/outbox"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"github.com/industrial-ai/surveillance/backend/internal/presentation/httpapi"
	"github.com/industrial-ai/surveillance/backend/internal/presentation/ws"
)

// defaultMemoryLimitMB is the soft heap target. Past it the Go GC runs harder instead of letting
// transient allocations (64 MB per password check) pile up. Override with EDGED_MEMORY_LIMIT_MB.
const defaultMemoryLimitMB = 512

func applyMemoryLimit() {
	mb := int64(defaultMemoryLimitMB)
	if v, err := strconv.ParseInt(os.Getenv("EDGED_MEMORY_LIMIT_MB"), 10, 64); err == nil && v > 0 {
		mb = v
	}
	debug.SetMemoryLimit(mb << 20)
}

func main() {
	applyMemoryLimit()
	if len(os.Args) == 2 && os.Args[1] == "bootstrap-admin" {
		os.Exit(bootstrap())
	}
	if len(os.Args) == 2 && os.Args[1] == "reset-admin" {
		os.Exit(resetAdmin())
	}
	if len(os.Args) >= 2 && os.Args[1] == "gen-local-ca" {
		os.Exit(genLocalCA(os.Args[2:]))
	}
	log.Println("=================================================================")
	log.Println("   SHAWAF AI — Industrial Surveillance Edge Daemon (edged)")
	log.Println("   Architecture: On-Premises Multi-Site Edge with RLS Isolation")
	log.Println("=================================================================")

	// 1. Reconcile Configuration via Typed Config
	cfg, err := config.Load()
	if err != nil {
		log.Fatalf("[Init] Failed to load configuration: %v", err)
	}
	if err := cfg.ValidateServiceToken(); err != nil {
		log.Fatalf("[Init] FATAL SECURITY ERROR: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// 2. Database Connection Pool
	log.Print("[Init] Connecting to configured PostgreSQL database ...")
	db, err := sql.Open("postgres", cfg.DatabaseURL)
	if err != nil {
		log.Fatalf("[Init] Failed to open PostgreSQL connection: %v", err)
	}
	db.SetMaxOpenConns(cfg.DBMaxOpenConns)
	db.SetMaxIdleConns(cfg.DBMaxOpenConns / 2)
	db.SetConnMaxLifetime(5 * time.Minute)

	if err := db.Ping(); err != nil {
		log.Printf("[Init] Warning: PostgreSQL not reachable at startup (%v). Daemon will continue in stand-by.", err)
	} else {
		log.Println("[Init] PostgreSQL connected and verified.")
	}
	defer db.Close()

	if os.Getenv("EDGED_ENCRYPTION_KEY") == "" {
		os.Setenv("EDGED_ENCRYPTION_KEY", cfg.EncryptionKey)
	}
	if err := postgres.EncryptCameraInventory(ctx, db); err != nil {
		log.Fatal("Camera inventory encryption failed. Check the existing encryption key. No camera service started.")
	}

	go postgres.RunPartitionMaintenance(ctx, db, 24*time.Hour)

	// 3. Domain Repositories & Application Services
	pgRepo := postgres.NewPostgresRepo(db)
	ingestionSvc := application.NewIngestionService(pgRepo).WithZoneRules(pgRepo)

	// 4. WebSocket Hub
	wsHub := ws.NewHub()
	go wsHub.Run()

	// 5. Outbox Dispatcher (SKIP LOCKED + LISTEN/NOTIFY)
	dispatcher := outbox.NewDispatcher(db)
	dispatcher.RegisterChannel(wsHub)
	dispatcher.Start(ctx, cfg.DatabaseURL)
	defer dispatcher.Stop()

	// 6. Coverage-Lost Watchdog (NFR-OBS-002: < 15s)
	watchdog := application.NewCoverageWatchdog(db, pgRepo, cfg.CoverageLostTimeoutSec)
	watchdog.Start(ctx)
	defer watchdog.Stop()

	// 7. Go2rtc Zero-Trust Proxy & Stream Gateway
	go2rtcProxy := go2rtc.NewProxy(cfg.Go2RTCInternalURL)
	streamGateway := go2rtc.NewStreamGateway(cfg.Go2RTCInternalURL)
	identityAdapter := governance.NewBlockedIdentityAdapter()

	// 8. gRPC Ingestion Server with Shared-Secret Auth
	grpcServer := grpcserver.NewIngestionServer(cfg.GRPCAddr, ingestionSvc, cfg.WorkerSharedToken)
	if err := grpcServer.Start(); err != nil {
		// Without ingestion the system looks alive but records nothing. Fail loudly instead.
		log.Fatalf("[gRPC] ingestion listener failed to start on %s: %v", cfg.GRPCAddr, err)
	}
	defer grpcServer.Stop()

	// 9. HTTP REST & WebSocket Server (with Hexagonal Integration Ports)
	apiServer := httpapi.NewServer(db, pgRepo, ingestionSvc, go2rtcProxy, wsHub, cfg.JWTSecret)
	apiServer.SetTokenSigningKey(cfg.TokenSigningKey)
	apiServer.SetWorkerSharedToken(cfg.WorkerSharedToken)
	apiServer.SetEncryptionKey(cfg.EncryptionKey)
	apiServer.SetEvidenceDir(cfg.EvidenceDir)
	apiServer.SetPorts(pgRepo, streamGateway, identityAdapter, identityAdapter)
	watchdog.SetInferenceProbe(apiServer.InferenceRunning)
	incidentCtx, stopIncidents := context.WithCancel(context.Background())
	defer stopIncidents()
	apiServer.StartIncidentSync(incidentCtx, 5*time.Second)
	apiServer.StartInferenceReconciler(incidentCtx, 15*time.Second)
	apiServer.StartRetentionSweeper(incidentCtx, time.Hour)
	apiServer.StartVisitExpirySweeper(incidentCtx, 5*time.Minute)
	// Live producers are created only for authenticated viewing sessions.

	mux := http.NewServeMux()
	apiServer.RegisterRoutes(mux)

	httpServer := &http.Server{
		Addr:              cfg.HTTPAddr,
		Handler:           apiServer.Handler(mux),
		ReadTimeout:       15 * time.Second,
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    64 << 10,
	}

	go func() {
		log.Printf("[HTTP] Shawaf AI API & WebSocket listening on %s", cfg.HTTPAddr)
		if err := httpServer.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("[HTTP] Server fatal: %v", err)
		}
	}()

	// 9b. HTTPS listener (opt-in via EDGED_TLS_CERT_FILE/EDGED_TLS_KEY_FILE). Plain HTTP
	// keeps serving either way during the migration to TLS; see tls_server.go.
	httpsServer := startTLSListener(cfg, apiServer.Handler(mux))

	// 10. Graceful Shutdown
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	<-sigCh

	log.Println("\n[Shutdown] Termination signal received. Initiating graceful shutdown...")
	shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer shutdownCancel()

	if err := httpServer.Shutdown(shutdownCtx); err != nil {
		log.Printf("[Shutdown] HTTP server forced shutdown: %v", err)
	}
	if httpsServer != nil {
		if err := httpsServer.Shutdown(shutdownCtx); err != nil {
			log.Printf("[Shutdown] HTTPS server forced shutdown: %v", err)
		}
	}

	log.Println("[Shutdown] Shawaf AI Edge Daemon stopped safely.")
}
