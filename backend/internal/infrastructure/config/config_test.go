package config

import (
	"os"
	"path/filepath"
	"testing"
)

func TestConfig_Defaults(t *testing.T) {
	os.Clearenv()
	cfg, err := Load()
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	if cfg.HTTPAddr != ":8080" {
		t.Errorf("expected HTTPAddr :8080, got %s", cfg.HTTPAddr)
	}
	if cfg.GRPCAddr != ":50051" {
		t.Errorf("expected GRPCAddr :50051, got %s", cfg.GRPCAddr)
	}
	if cfg.JWTSecret != "local_dev_jwt_hmac_secret_32bytes_min_0001" {
		t.Errorf("unexpected JWTSecret: %s", cfg.JWTSecret)
	}
	if cfg.TokenSigningKey != "local_dev_operator_token_signing_key_32bytes_min_04" {
		t.Errorf("unexpected TokenSigningKey: %s", cfg.TokenSigningKey)
	}
	if cfg.WorkerSharedToken != "local_dev_worker_grpc_shared_secret_token_03" {
		t.Errorf("unexpected WorkerSharedToken: %s", cfg.WorkerSharedToken)
	}
	if cfg.EncryptionKey != "local_dev_master_aes256_key_32chars01" {
		t.Errorf("unexpected EncryptionKey: %s", cfg.EncryptionKey)
	}
}

func TestConfig_FileSecrets(t *testing.T) {
	tempDir := t.TempDir()

	jwtFile := filepath.Join(tempDir, "jwt.secret")
	tokenFile := filepath.Join(tempDir, "token.key")
	workerFile := filepath.Join(tempDir, "worker.secret")
	encFile := filepath.Join(tempDir, "enc.key")
	pwFile := filepath.Join(tempDir, "postgres.pw")

	os.WriteFile(jwtFile, []byte("prod_vault_jwt_secret_99999999\n"), 0600)
	os.WriteFile(tokenFile, []byte("prod_vault_operator_token_key_8888\r\n"), 0600)
	os.WriteFile(workerFile, []byte("prod_vault_worker_token_77777777\n"), 0600)
	os.WriteFile(encFile, []byte("prod_vault_aes256_key_666666666\n"), 0600)
	os.WriteFile(pwFile, []byte("prod_vault_db_pw_555555555\n"), 0600)

	os.Setenv("EDGED_JWT_SECRET_FILE", jwtFile)
	os.Setenv("TOKEN_SIGNING_KEY_FILE", tokenFile)
	os.Setenv("WORKER_TOKEN_FILE", workerFile)
	os.Setenv("EDGED_ENCRYPTION_KEY_FILE", encFile)
	os.Setenv("POSTGRES_PASSWORD_FILE", pwFile)
	defer os.Clearenv()

	cfg, err := Load()
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}

	if cfg.JWTSecret != "prod_vault_jwt_secret_99999999" {
		t.Errorf("expected file-loaded JWTSecret, got %s", cfg.JWTSecret)
	}
	if cfg.TokenSigningKey != "prod_vault_operator_token_key_8888" {
		t.Errorf("expected file-loaded TokenSigningKey, got %s", cfg.TokenSigningKey)
	}
	if cfg.WorkerSharedToken != "prod_vault_worker_token_77777777" {
		t.Errorf("expected file-loaded WorkerSharedToken, got %s", cfg.WorkerSharedToken)
	}
	if cfg.EncryptionKey != "prod_vault_aes256_key_666666666" {
		t.Errorf("expected file-loaded EncryptionKey, got %s", cfg.EncryptionKey)
	}
	expectedDB := "postgres://app_runtime:prod_vault_db_pw_555555555@localhost:5432/surveillance?sslmode=disable"
	if cfg.DatabaseURL != expectedDB {
		t.Errorf("expected file-loaded DatabaseURL %s, got %s", expectedDB, cfg.DatabaseURL)
	}
}
