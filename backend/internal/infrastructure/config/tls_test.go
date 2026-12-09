package config

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"math/big"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/localca"
)

func TestLoadTLSConfigNotConfigured(t *testing.T) {
	cfg := &Config{}
	if cfg.TLSRequested() {
		t.Fatal("no files set must mean TLS not requested")
	}
	tlsCfg, info, err := cfg.LoadTLSConfig()
	if err != nil || tlsCfg != nil || info != nil {
		t.Fatalf("unconfigured TLS must be a quiet no-op, got cfg=%v info=%v err=%v", tlsCfg, info, err)
	}
}

func TestLoadTLSConfigRequiresBothFiles(t *testing.T) {
	for _, cfg := range []*Config{
		{TLSCertFile: "/tmp/whatever.crt"},
		{TLSKeyFile: "/tmp/whatever.key"},
	} {
		if _, _, err := cfg.LoadTLSConfig(); err == nil {
			t.Fatalf("only one file set (%+v) must be an error", cfg)
		}
	}
}

func TestLoadTLSConfigMissingFiles(t *testing.T) {
	cfg := &Config{TLSCertFile: "/nonexistent/server.crt", TLSKeyFile: "/nonexistent/server.key"}
	if _, _, err := cfg.LoadTLSConfig(); err == nil {
		t.Fatal("missing certificate files must be an error")
	}
}

func TestLoadTLSConfigValidPair(t *testing.T) {
	dir := t.TempDir()
	res, err := localca.Ensure(dir, []string{"localhost", "127.0.0.1"}, false, false)
	if err != nil {
		t.Fatalf("generate pair: %v", err)
	}
	cfg := &Config{TLSCertFile: res.ServerCertFile, TLSKeyFile: res.ServerKeyFile}
	tlsCfg, info, err := cfg.LoadTLSConfig()
	if err != nil {
		t.Fatalf("valid pair must load: %v", err)
	}
	if tlsCfg.MinVersion != tls.VersionTLS12 {
		t.Fatalf("MinVersion = %x, want TLS 1.2", tlsCfg.MinVersion)
	}
	if info.FingerprintSHA256 != res.ServerFingerprint {
		t.Fatalf("fingerprint mismatch: config %s, generator %s", info.FingerprintSHA256, res.ServerFingerprint)
	}
	if len(info.DNSNames) != 1 || info.DNSNames[0] != "localhost" || len(info.IPAddresses) != 1 {
		t.Fatalf("unexpected SANs in info: %+v", info)
	}
}

func TestLoadTLSConfigMismatchedPair(t *testing.T) {
	dir := t.TempDir()
	a, err := localca.Ensure(filepath.Join(dir, "a"), []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("generate a: %v", err)
	}
	b, err := localca.Ensure(filepath.Join(dir, "b"), []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("generate b: %v", err)
	}
	cfg := &Config{TLSCertFile: a.ServerCertFile, TLSKeyFile: b.ServerKeyFile}
	if _, _, err := cfg.LoadTLSConfig(); err == nil {
		t.Fatal("a certificate with another certificate's key must be an error")
	}
}

func TestLoadTLSConfigExpiredCertificate(t *testing.T) {
	dir := t.TempDir()
	certPath, keyPath := writeSelfSigned(t, dir, time.Now().Add(-48*time.Hour), time.Now().Add(-time.Hour))
	cfg := &Config{TLSCertFile: certPath, TLSKeyFile: keyPath}
	if _, _, err := cfg.LoadTLSConfig(); err == nil {
		t.Fatal("an expired certificate must be an error")
	}
}

// writeSelfSigned writes a throwaway self-signed pair with the given validity window.
func writeSelfSigned(t *testing.T, dir string, notBefore, notAfter time.Time) (string, string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatalf("generate key: %v", err)
	}
	tpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "expired.test"},
		NotBefore:    notBefore,
		NotAfter:     notAfter,
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{"expired.test"},
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, tpl, &key.PublicKey, key)
	if err != nil {
		t.Fatalf("create cert: %v", err)
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatalf("marshal key: %v", err)
	}
	certPath := filepath.Join(dir, "server.crt")
	keyPath := filepath.Join(dir, "server.key")
	if err := os.WriteFile(certPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyPath, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER}), 0o600); err != nil {
		t.Fatal(err)
	}
	return certPath, keyPath
}
