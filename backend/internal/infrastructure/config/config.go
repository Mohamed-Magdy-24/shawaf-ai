package config

import (
	"fmt"
	"os"
	"strconv"
	"strings"
)

// Config encapsulates typed configuration for the edged daemon loaded from environment variables or Docker secrets files
type Config struct {
	DatabaseURL            string
	HTTPAddr               string
	GRPCAddr               string
	Go2RTCInternalURL      string
	JWTSecret              string
	TokenSigningKey        string
	WorkerSharedToken      string
	EncryptionKey          string
	EvidenceDir            string
	CoverageLostTimeoutSec float64
	SiteBNFID              string
	SiteRNFID              string
}

// Load reads and parses configuration from environment variables and secret files
func Load() (*Config, error) {
	dbPassword := getEnvOrFile(
		[]string{"POSTGRES_RUNTIME_PASSWORD", "POSTGRES_PASSWORD"},
		[]string{"POSTGRES_RUNTIME_PASSWORD_FILE", "POSTGRES_PASSWORD_FILE"},
		"local_dev_runtime_secret_change_me",
	)

	hasPasswordFile := os.Getenv("POSTGRES_RUNTIME_PASSWORD_FILE") != "" || os.Getenv("POSTGRES_PASSWORD_FILE") != ""
	dbURL := getEnvFirst([]string{"POSTGRES_DSN", "DATABASE_URL"}, "")
	if dbURL == "" || hasPasswordFile {
		dbURL = fmt.Sprintf("postgres://%s:%s@%s:%s/%s?sslmode=disable",
			getEnvFirst([]string{"POSTGRES_RUNTIME_USER", "POSTGRES_USER"}, "app_runtime"),
			dbPassword,
			getEnvFirst([]string{"POSTGRES_HOST"}, "localhost"),
			getEnvFirst([]string{"POSTGRES_PORT"}, "5432"),
			getEnvFirst([]string{"POSTGRES_DB"}, "surveillance"),
		)
	}

	httpAddr := getEnvFirst([]string{"EDGED_HTTP_ADDR", "HTTP_PORT"}, ":8080")
	grpcAddr := getEnvFirst([]string{"EDGED_GRPC_ADDR", "GRPC_PORT"}, ":50051")
	go2rtcURL := getEnvFirst([]string{"GO2RTC_INTERNAL_URL", "GO2RTC_URL"}, "http://localhost:1984")

	jwtSecret := getEnvOrFile(
		[]string{"EDGED_JWT_SECRET", "JWT_SECRET"},
		[]string{"EDGED_JWT_SECRET_FILE", "JWT_SECRET_FILE"},
		"local_dev_jwt_hmac_secret_32bytes_min_0001",
	)

	tokenSigningKey := getEnvOrFile(
		[]string{"EDGED_TOKEN_SIGNING_KEY", "TOKEN_SIGNING_KEY"},
		[]string{"EDGED_TOKEN_SIGNING_KEY_FILE", "TOKEN_SIGNING_KEY_FILE"},
		"local_dev_operator_token_signing_key_32bytes_min_04",
	)

	workerToken := getEnvOrFile(
		[]string{"EDGED_WORKER_SHARED_TOKEN", "WORKER_TOKEN"},
		[]string{"EDGED_WORKER_SHARED_TOKEN_FILE", "WORKER_TOKEN_FILE"},
		"local_dev_worker_grpc_shared_secret_token_03",
	)

	encKey := getEnvOrFile(
		[]string{"EDGED_ENCRYPTION_KEY", "ENCRYPTION_KEY"},
		[]string{"EDGED_ENCRYPTION_KEY_FILE", "ENCRYPTION_KEY_FILE"},
		"local_dev_master_aes256_key_32chars01",
	)

	evidenceDir := getEnvFirst([]string{"EDGED_EVIDENCE_DIR", "EVIDENCE_DIR"}, "/var/lib/surveillance/evidence")
	timeoutSecStr := getEnvFirst([]string{"EDGED_COVERAGE_LOST_TIMEOUT_SEC", "COVERAGE_LOST_TIMEOUT_SECONDS"}, "15.0")
	timeoutSec, err := strconv.ParseFloat(timeoutSecStr, 64)
	if err != nil {
		timeoutSec = 15.0
	}

	return &Config{
		DatabaseURL:            dbURL,
		HTTPAddr:               httpAddr,
		GRPCAddr:               grpcAddr,
		Go2RTCInternalURL:      go2rtcURL,
		JWTSecret:              jwtSecret,
		TokenSigningKey:        tokenSigningKey,
		WorkerSharedToken:      workerToken,
		EncryptionKey:          encKey,
		EvidenceDir:            evidenceDir,
		CoverageLostTimeoutSec: timeoutSec,
		SiteBNFID:              getEnvFirst([]string{"SITE_BNF_ID"}, "11111111-1111-1111-1111-111111111111"),
		SiteRNFID:              getEnvFirst([]string{"SITE_RNF_ID"}, "22222222-2222-2222-2222-222222222222"),
	}, nil
}

func getEnvFirst(keys []string, fallback string) string {
	for _, key := range keys {
		if val := os.Getenv(key); val != "" {
			return val
		}
	}
	return fallback
}

func getEnvOrFile(keys []string, fileKeys []string, fallback string) string {
	for _, key := range keys {
		if val := os.Getenv(key); val != "" {
			return val
		}
	}
	for _, fileKey := range fileKeys {
		if path := os.Getenv(fileKey); path != "" {
			if content, err := os.ReadFile(path); err == nil {
				return strings.TrimRight(string(content), "\r\n")
			}
		}
	}
	return fallback
}
