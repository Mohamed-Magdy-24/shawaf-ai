package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestConfig_Defaults(t *testing.T) {
	os.Clearenv()
	_, err := Load()
	if err == nil {
		t.Fatal("missing secrets must fail closed")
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
	os.WriteFile(encFile, []byte("prod_vault_aes256_key_6666666666666666\n"), 0600)
	os.WriteFile(pwFile, []byte("prod_vault_db_pw_555555555\n"), 0600)

	os.Setenv("EDGED_JWT_SECRET_FILE", jwtFile)
	os.Setenv("TOKEN_SIGNING_KEY_FILE", tokenFile)
	os.Setenv("WORKER_TOKEN_FILE", workerFile)
	os.Setenv("EDGED_ENCRYPTION_KEY_FILE", encFile)
	os.Setenv("POSTGRES_PASSWORD_FILE", pwFile)
	os.Setenv("POSTGRES_HOST", "db.internal")
	os.Setenv("GO2RTC_INTERNAL_URL", "http://go2rtc.internal:1984")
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
	if cfg.EncryptionKey != "prod_vault_aes256_key_6666666666666666" {
		t.Errorf("expected file-loaded EncryptionKey, got %s", cfg.EncryptionKey)
	}
	expectedDB := "postgres://app_runtime:prod_vault_db_pw_555555555@db.internal:5432/surveillance?sslmode=disable"
	if cfg.DatabaseURL != expectedDB {
		t.Errorf("expected file-loaded DatabaseURL %s, got %s", expectedDB, cfg.DatabaseURL)
	}
}

func TestRejectPlaceholderSecrets(t *testing.T) {
	for _, value := range []string{"", "CHANGEME_GENERATE_SECRET_MIN32_HEX", "REPLACE_WITH_GENERATED_TOKEN", "local_dev_secret_long_enough_to_pass_length"} {
		if ValidateSecret("test", value) == nil {
			t.Fatal("placeholder accepted")
		}
	}
	if ValidateSecret("test", "f4d3f859809543efd38db0f9c395375b") != nil {
		t.Fatal("generated-shaped token rejected")
	}
}

func TestEncryptionKeyBoundaries(t *testing.T) {
	for _, n := range []int{24, 31, 32} {
		e := ValidateSecret("encryption key", strings.Repeat("k", n))
		if (n < 32) != (e != nil) {
			t.Fatalf("boundary %d", n)
		}
	}
}
func TestEncryptionAliasesUseSameBoundary(t *testing.T) {
	for _, name := range []string{"encryption key", "EDGED_ENCRYPTION_KEY", "ENCRYPTION_KEY"} {
		if ValidateSecret(name, strings.Repeat("x", 31)) == nil || ValidateSecret(name, strings.Repeat("x", 32)) != nil {
			t.Fatal(name)
		}
	}
}

func TestLoadFailsFastWithoutHostOrGo2RTC(t *testing.T) {
	tempDir := t.TempDir()
	write := func(name, v string) string {
		p := filepath.Join(tempDir, name)
		os.WriteFile(p, []byte(v+"\n"), 0600)
		return p
	}
	base := func() {
		os.Clearenv()
		os.Setenv("EDGED_JWT_SECRET_FILE", write("j", "prod_vault_jwt_secret_99999999"))
		os.Setenv("TOKEN_SIGNING_KEY_FILE", write("t", "prod_vault_operator_token_key_8888"))
		os.Setenv("WORKER_TOKEN_FILE", write("w", "prod_vault_worker_token_77777777"))
		os.Setenv("EDGED_ENCRYPTION_KEY_FILE", write("e", "prod_vault_aes256_key_6666666666666666"))
		os.Setenv("POSTGRES_PASSWORD_FILE", write("p", "prod_vault_db_pw_555555555"))
	}
	defer os.Clearenv()

	base()
	os.Setenv("GO2RTC_INTERNAL_URL", "http://go2rtc:1984")
	if _, err := Load(); err == nil {
		t.Fatal("expected failure without POSTGRES_HOST: no implicit localhost")
	}
	base()
	os.Setenv("POSTGRES_HOST", "db")
	if _, err := Load(); err == nil {
		t.Fatal("expected failure without GO2RTC_INTERNAL_URL: no implicit localhost")
	}
}

func TestConfig_PoolAndTimeoutAreValidated(t *testing.T) {
	setup := func() {
		os.Clearenv()
		os.Setenv("EDGED_JWT_SECRET", "prod_vault_jwt_secret_99999999")
		os.Setenv("TOKEN_SIGNING_KEY", "prod_vault_operator_token_key_8888")
		os.Setenv("WORKER_TOKEN", "prod_vault_worker_token_77777777")
		os.Setenv("EDGED_ENCRYPTION_KEY", "prod_vault_aes256_key_6666666666666666")
		os.Setenv("POSTGRES_PASSWORD", "prod_vault_db_pw_555555555")
		os.Setenv("POSTGRES_HOST", "db.internal")
		os.Setenv("GO2RTC_INTERNAL_URL", "http://go2rtc.internal:1984")
	}
	defer os.Clearenv()
	setup()
	cfg, err := Load()
	if err != nil || cfg.DBMaxOpenConns != 25 {
		t.Fatalf("default pool size must be 25, got %v err=%v", cfg, err)
	}
	for _, bad := range []string{"0", "1", "abc", "500"} {
		setup()
		os.Setenv("EDGED_DB_MAX_OPEN_CONNS", bad)
		if _, err := Load(); err == nil {
			t.Errorf("EDGED_DB_MAX_OPEN_CONNS=%q must be rejected", bad)
		}
	}
	setup()
	os.Setenv("EDGED_COVERAGE_LOST_TIMEOUT_SEC", "soon")
	if _, err := Load(); err == nil {
		t.Error("a non-numeric coverage timeout must be rejected, not silently defaulted")
	}
}

func TestConfig_DBSSLMode(t *testing.T) {
	base := func() {
		os.Clearenv()
		os.Setenv("EDGED_JWT_SECRET", "prod_vault_jwt_secret_99999999")
		os.Setenv("TOKEN_SIGNING_KEY", "prod_vault_operator_token_key_8888")
		os.Setenv("WORKER_TOKEN", "prod_vault_worker_token_77777777")
		os.Setenv("EDGED_ENCRYPTION_KEY", "prod_vault_aes256_key_6666666666666666")
		os.Setenv("POSTGRES_PASSWORD", "prod_vault_db_pw_555555555")
		os.Setenv("POSTGRES_HOST", "db.internal")
		os.Setenv("GO2RTC_INTERNAL_URL", "http://go2rtc.internal:1984")
	}
	defer os.Clearenv()

	base()
	cfg, err := Load()
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !strings.HasSuffix(cfg.DatabaseURL, "?sslmode="+DefaultDBSSLMode) {
		t.Fatalf("default sslmode not applied: %s", cfg.DatabaseURL)
	}

	base()
	os.Setenv("POSTGRES_SSLMODE", "verify-full")
	cfg, err = Load()
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !strings.HasSuffix(cfg.DatabaseURL, "?sslmode=verify-full") {
		t.Fatalf("POSTGRES_SSLMODE not honoured: %s", cfg.DatabaseURL)
	}

	base()
	os.Setenv("POSTGRES_SSLMODE", "off")
	if _, err = Load(); err == nil {
		t.Fatal("an unknown sslmode must be rejected, not passed to the driver")
	}
}

func TestConfig_ProductionRefusesWeakDBTransport(t *testing.T) {
	defer os.Clearenv()
	set := func(env map[string]string) {
		os.Clearenv()
		os.Setenv("EDGED_JWT_SECRET", "prod_vault_jwt_secret_99999999")
		os.Setenv("TOKEN_SIGNING_KEY", "prod_vault_operator_token_key_8888")
		os.Setenv("WORKER_TOKEN", "prod_vault_worker_token_77777777")
		os.Setenv("EDGED_ENCRYPTION_KEY", "prod_vault_aes256_key_6666666666666666")
		os.Setenv("GO2RTC_INTERNAL_URL", "http://go2rtc.internal:1984")
		os.Setenv("EDGED_REQUIRE_DB_TLS", "true")
		for k, v := range env {
			os.Setenv(k, v)
		}
	}
	parts := func(mode, root string) map[string]string {
		m := map[string]string{"POSTGRES_PASSWORD": "prod_vault_db_pw_555555555", "POSTGRES_HOST": "db.internal"}
		if mode != "" {
			m["POSTGRES_SSLMODE"] = mode
		}
		if root != "" {
			m["POSTGRES_SSLROOTCERT"] = root
		}
		return m
	}
	for name, env := range map[string]map[string]string{
		"default mode":       parts("", ""),
		"disable":            parts("disable", "/ca.crt"),
		"require":            parts("require", "/ca.crt"),
		"verify-ca":          parts("verify-ca", "/ca.crt"),
		"full URL verify-ca": {"POSTGRES_DSN": "postgres://app_runtime:prod_vault_db_pw_555555555@db.internal:5432/surveillance?sslmode=verify-ca&sslrootcert=/ca.crt"},
		"verify-full no CA":  parts("verify-full", ""),
		"full URL disable":   {"POSTGRES_DSN": "postgres://app_runtime:prod_vault_db_pw_555555555@db.internal:5432/surveillance?sslmode=disable"},
		"full URL no mode":   {"DATABASE_URL": "postgres://app_runtime:prod_vault_db_pw_555555555@db.internal:5432/surveillance"},
		"full URL require":   {"POSTGRES_DSN": "postgres://app_runtime:prod_vault_db_pw_555555555@db.internal:5432/surveillance?sslmode=require&sslrootcert=/ca.crt"},
	} {
		set(env)
		if _, err := Load(); err == nil {
			t.Fatalf("production started with weak database transport: %s", name)
		}
	}
	for name, env := range map[string]map[string]string{
		"verify-full":     parts("verify-full", "/ca.crt"),
		"full URL verify": {"POSTGRES_DSN": "postgres://app_runtime:prod_vault_db_pw_555555555@db.internal:5432/surveillance?sslmode=verify-full&sslrootcert=/ca.crt"},
	} {
		set(env)
		if _, err := Load(); err != nil {
			t.Fatalf("%s rejected: %v", name, err)
		}
	}
}
