package config

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"fmt"
	"net/url"
	"os"
	"strconv"
	"strings"
)

// Burned token SHA-256 hashes: ensures burned literal strings never exist in codebase.
const (
	burnedTokenSHA256_1 = "52dc23ce69aabe256c2852434b111a51f118516206535c8f2455e77400df3a6e"
	burnedTokenSHA256_2 = "c68958e31c1f70c3f7a8f611462b9f4b5c32056880afcf02934a17b155513a7e"
)

// Config encapsulates typed configuration for the edged daemon loaded from environment variables or Docker secrets files
type Config struct {
	DatabaseURL            string
	DBMaxOpenConns         int
	HTTPAddr               string
	HTTPSAddr              string
	TLSCertFile            string
	TLSKeyFile             string
	GRPCAddr               string
	Go2RTCInternalURL      string
	JWTSecret              string
	TokenSigningKey        string
	WorkerSharedToken      string
	EdgeServiceToken       string
	EncryptionKey          string
	EvidenceDir            string
	CoverageLostTimeoutSec float64
}

// IsBurnedToken checks whether a candidate secret matches either burned token without storing plain literals
func IsBurnedToken(token string) bool {
	if token == "" {
		return false
	}
	h := sha256.Sum256([]byte(token))
	hHex := hex.EncodeToString(h[:])
	return subtle.ConstantTimeCompare([]byte(hHex), []byte(burnedTokenSHA256_1)) == 1 ||
		subtle.ConstantTimeCompare([]byte(hHex), []byte(burnedTokenSHA256_2)) == 1
}

// MinServiceTokenLen is the shortest service token accepted at startup (a 16-byte random value in hex).
const MinServiceTokenLen = 32

// ValidateServiceToken verifies at startup that the service token is configured and not burned
func (c *Config) ValidateServiceToken() error {
	token := c.EdgeServiceToken
	if token == "" {
		token = c.WorkerSharedToken
	}
	if token == "" {
		return fmt.Errorf("edge service token (EDGE_SERVICE_TOKEN) is unset: service token is required at startup")
	}
	if len(token) < MinServiceTokenLen {
		return fmt.Errorf("edge service token is too short: use at least %d random characters", MinServiceTokenLen)
	}
	if IsBurnedToken(token) {
		return fmt.Errorf("edge service token matches burned literal secret: rotated token is required")
	}
	return nil
}

// DefaultDBSSLMode is the database TLS mode when POSTGRES_SSLMODE is not set. The single-PC deployment keeps
// Postgres on a private container network with no certificate, so the default stays "disable";
// a server or remote database sets POSTGRES_SSLMODE=require, verify-ca or verify-full.
const DefaultDBSSLMode = "disable"

var validDBSSLModes = map[string]bool{
	"disable": true, "allow": true, "prefer": true, "require": true, "verify-ca": true, "verify-full": true,
}

// checkDBTLS enforces production database transport: the server certificate must be verified against a CA file
// and its host name must match, so an attacker on the network cannot sit in the middle. "verify-ca" and "require"
// do not check the host name, so only "verify-full" is accepted.
func checkDBTLS(dsn string) error {
	u, err := url.Parse(dsn)
	if err != nil || (u.Scheme != "postgres" && u.Scheme != "postgresql") {
		return fmt.Errorf("EDGED_REQUIRE_DB_TLS is set: the database connection must be a postgres:// URL so its TLS settings can be checked")
	}
	q := u.Query()
	if m := q.Get("sslmode"); m != "verify-full" {
		return fmt.Errorf("EDGED_REQUIRE_DB_TLS is set but sslmode is %q: production must use verify-full", m)
	}
	if q.Get("sslrootcert") == "" {
		return fmt.Errorf("EDGED_REQUIRE_DB_TLS is set but no CA file is given: set POSTGRES_SSLROOTCERT or sslrootcert in the URL")
	}
	return nil
}

// Load reads and parses configuration from environment variables and secret files
func Load() (*Config, error) {
	dbPassword := getEnvOrFile(
		[]string{"POSTGRES_RUNTIME_PASSWORD", "POSTGRES_PASSWORD"},
		[]string{"POSTGRES_RUNTIME_PASSWORD_FILE", "POSTGRES_PASSWORD_FILE"},
		"",
	)

	dbHost := getEnvFirst([]string{"POSTGRES_HOST"}, "")
	hasPasswordFile := os.Getenv("POSTGRES_RUNTIME_PASSWORD_FILE") != "" || os.Getenv("POSTGRES_PASSWORD_FILE") != ""
	dbURL := getEnvFirst([]string{"POSTGRES_DSN", "DATABASE_URL"}, "")
	if dbURL == "" || hasPasswordFile {
		if dbPassword == "" {
			return nil, fmt.Errorf("database credential required; set POSTGRES_DSN or runtime password")
		}
		if dbHost == "" {
			return nil, fmt.Errorf("database host required; set POSTGRES_DSN or POSTGRES_HOST (no implicit localhost fallback)")
		}
		sslMode := getEnvFirst([]string{"POSTGRES_SSLMODE"}, DefaultDBSSLMode)
		if !validDBSSLModes[sslMode] {
			return nil, fmt.Errorf("POSTGRES_SSLMODE %q is not a libpq sslmode (disable, allow, prefer, require, verify-ca, verify-full)", sslMode)
		}
		dbURL = fmt.Sprintf("postgres://%s:%s@%s:%s/%s?sslmode=%s",
			getEnvFirst([]string{"POSTGRES_RUNTIME_USER", "POSTGRES_USER"}, "app_runtime"),
			dbPassword,
			dbHost,
			getEnvFirst([]string{"POSTGRES_PORT"}, "5432"),
			getEnvFirst([]string{"POSTGRES_DB"}, "surveillance"),
			sslMode,
		)
		if rootCert := getEnvFirst([]string{"POSTGRES_SSLROOTCERT"}, ""); rootCert != "" {
			dbURL += "&sslrootcert=" + url.QueryEscape(rootCert)
		}
	}
	// Applies to every source of the connection string, including a full POSTGRES_DSN / DATABASE_URL.
	if os.Getenv("EDGED_REQUIRE_DB_TLS") == "true" {
		if err := checkDBTLS(dbURL); err != nil {
			return nil, err
		}
	}

	parsedDB, parseErr := url.Parse(dbURL)
	if parseErr != nil || parsedDB.User == nil {
		return nil, fmt.Errorf("valid database URL with explicit credentials required")
	}
	if password, ok := parsedDB.User.Password(); ok && password != "" {
		if err := ValidateSecret("database password", password); err != nil {
			return nil, err
		}
	}
	httpAddr := getEnvFirst([]string{"EDGED_HTTP_ADDR", "HTTP_PORT"}, ":8080")
	httpsAddr := getEnvFirst([]string{"EDGED_HTTPS_ADDR"}, ":8443")
	tlsCertFile := getEnvFirst([]string{"EDGED_TLS_CERT_FILE"}, "")
	tlsKeyFile := getEnvFirst([]string{"EDGED_TLS_KEY_FILE"}, "")
	grpcAddr := getEnvFirst([]string{"EDGED_GRPC_ADDR", "GRPC_PORT"}, ":50051")
	go2rtcURL := getEnvFirst([]string{"GO2RTC_INTERNAL_URL", "GO2RTC_URL"}, "")
	if go2rtcURL == "" {
		return nil, fmt.Errorf("go2rtc URL required; set GO2RTC_INTERNAL_URL (no implicit localhost fallback)")
	}

	jwtSecret := getEnvOrFile(
		[]string{"EDGED_JWT_SECRET", "JWT_SECRET"},
		[]string{"EDGED_JWT_SECRET_FILE", "JWT_SECRET_FILE"},
		"",
	)

	tokenSigningKey := getEnvOrFile(
		[]string{"EDGED_TOKEN_SIGNING_KEY", "TOKEN_SIGNING_KEY"},
		[]string{"EDGED_TOKEN_SIGNING_KEY_FILE", "TOKEN_SIGNING_KEY_FILE"},
		"",
	)

	edgeServiceToken := getEnvOrFile(
		[]string{"EDGE_SERVICE_TOKEN", "EDGED_WORKER_SHARED_TOKEN", "WORKER_TOKEN"},
		[]string{"EDGE_SERVICE_TOKEN_FILE", "EDGED_WORKER_SHARED_TOKEN_FILE", "WORKER_TOKEN_FILE"},
		"",
	)

	encKey := getEnvOrFile(
		[]string{"EDGED_ENCRYPTION_KEY", "ENCRYPTION_KEY"},
		[]string{"EDGED_ENCRYPTION_KEY_FILE", "ENCRYPTION_KEY_FILE"},
		"",
	)

	for name, value := range map[string]string{"JWT secret": jwtSecret, "operator signing key": tokenSigningKey, "encryption key": encKey, "ingestion token": edgeServiceToken} {
		if err := ValidateSecret(name, value); err != nil {
			return nil, err
		}
	}
	if os.Getenv("WORKER_CONTROL_URL") != "" {
		control := os.Getenv("WORKER_CONTROL_TOKEN")
		if err := ValidateSecret("worker control token", control); err != nil {
			return nil, err
		}
		if control == edgeServiceToken {
			return nil, fmt.Errorf("worker control token must differ from ingestion token")
		}
	}
	evidenceDir := getEnvFirst([]string{"EDGED_EVIDENCE_DIR", "EVIDENCE_DIR"}, "/var/lib/surveillance/evidence")
	timeoutSecStr := getEnvFirst([]string{"EDGED_COVERAGE_LOST_TIMEOUT_SEC", "COVERAGE_LOST_TIMEOUT_SECONDS"}, "15.0")
	timeoutSec, err := strconv.ParseFloat(timeoutSecStr, 64)
	if err != nil || timeoutSec <= 0 {
		return nil, fmt.Errorf("EDGED_COVERAGE_LOST_TIMEOUT_SEC must be a positive number of seconds, got %q", timeoutSecStr)
	}
	maxConns, err := strconv.Atoi(getEnvFirst([]string{"EDGED_DB_MAX_OPEN_CONNS"}, "25"))
	if err != nil || maxConns < 2 || maxConns > 200 {
		return nil, fmt.Errorf("EDGED_DB_MAX_OPEN_CONNS must be a whole number from 2 to 200")
	}

	return &Config{
		DatabaseURL:            dbURL,
		DBMaxOpenConns:         maxConns,
		HTTPAddr:               httpAddr,
		HTTPSAddr:              httpsAddr,
		TLSCertFile:            tlsCertFile,
		TLSKeyFile:             tlsKeyFile,
		GRPCAddr:               grpcAddr,
		Go2RTCInternalURL:      go2rtcURL,
		JWTSecret:              jwtSecret,
		TokenSigningKey:        tokenSigningKey,
		WorkerSharedToken:      edgeServiceToken,
		EdgeServiceToken:       edgeServiceToken,
		EncryptionKey:          encKey,
		EvidenceDir:            evidenceDir,
		CoverageLostTimeoutSec: timeoutSec,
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

// ValidateSecret rejects missing and template values without printing secrets.
func ValidateSecret(name, value string) error {
	lower := strings.ToLower(value)
	minimum := 24
	if strings.Contains(strings.ToLower(name), "encryption") {
		minimum = 32
	}
	if len(value) < minimum || strings.Contains(lower, "changeme") || strings.Contains(lower, "replace_with") || strings.Contains(lower, "local_dev_") || strings.Contains(lower, "secret_dev_pass") {
		return fmt.Errorf("%s is missing, too short or a placeholder", name)
	}
	return nil
}
