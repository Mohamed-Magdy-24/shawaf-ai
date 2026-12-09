package localca

import (
	"crypto/x509"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestEnsureGeneratesVerifiableChain(t *testing.T) {
	dir := t.TempDir()
	res, err := Ensure(dir, []string{"localhost", "192.168.1.20"}, false, false)
	if err != nil {
		t.Fatalf("Ensure: %v", err)
	}
	if !res.CreatedCA || !res.CreatedServer {
		t.Fatalf("first run must create both, got CA=%v server=%v", res.CreatedCA, res.CreatedServer)
	}
	if len(strings.Split(res.CAFingerprint, ":")) != 32 {
		t.Fatalf("CA fingerprint is not a colon-separated SHA-256: %q", res.CAFingerprint)
	}

	caCert, err := loadServerCert(res.CAFile)
	if err != nil {
		t.Fatalf("reload CA: %v", err)
	}
	serverCert, err := loadServerCert(res.ServerCertFile)
	if err != nil {
		t.Fatalf("reload server cert: %v", err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(caCert)
	for _, name := range []string{"localhost", "192.168.1.20"} {
		if _, err := serverCert.Verify(x509.VerifyOptions{Roots: pool, DNSName: name}); err != nil {
			t.Fatalf("server cert does not verify for %s: %v", name, err)
		}
	}
	if time.Until(serverCert.NotAfter) < 365*24*time.Hour {
		t.Fatalf("server cert expires too soon: %s", serverCert.NotAfter)
	}
}

func TestEnsureIsIdempotent(t *testing.T) {
	dir := t.TempDir()
	first, err := Ensure(dir, []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("first Ensure: %v", err)
	}
	second, err := Ensure(dir, []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("second Ensure: %v", err)
	}
	if second.CreatedCA || second.CreatedServer {
		t.Fatalf("second run must reuse, got CA=%v server=%v", second.CreatedCA, second.CreatedServer)
	}
	if first.CAFingerprint != second.CAFingerprint || first.ServerFingerprint != second.ServerFingerprint {
		t.Fatal("fingerprints changed across an idempotent re-run")
	}
}

func TestEnsureReissuesServerCertForNewHost(t *testing.T) {
	dir := t.TempDir()
	first, err := Ensure(dir, []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("first Ensure: %v", err)
	}
	second, err := Ensure(dir, []string{"localhost", "shawaf-pc"}, false, false)
	if err != nil {
		t.Fatalf("second Ensure: %v", err)
	}
	if second.CreatedCA {
		t.Fatal("adding a host must not replace the CA (phones would all break)")
	}
	if !second.CreatedServer {
		t.Fatal("adding a host must re-issue the server certificate")
	}
	if first.CAFingerprint != second.CAFingerprint {
		t.Fatal("CA fingerprint changed")
	}
}

func TestEnsureForceCAReplacesAuthority(t *testing.T) {
	dir := t.TempDir()
	first, err := Ensure(dir, []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("first Ensure: %v", err)
	}
	second, err := Ensure(dir, []string{"localhost"}, true, false)
	if err != nil {
		t.Fatalf("forced Ensure: %v", err)
	}
	if !second.CreatedCA || second.CAFingerprint == first.CAFingerprint {
		t.Fatal("-force-ca must create a new authority")
	}
}

func TestEnsureKeysArePrivate(t *testing.T) {
	dir := t.TempDir()
	res, err := Ensure(dir, []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("Ensure: %v", err)
	}
	for _, p := range []string{res.CAKeyFile, res.ServerKeyFile} {
		info, err := os.Stat(p)
		if err != nil {
			t.Fatalf("stat %s: %v", p, err)
		}
		if info.Mode().Perm() != 0o600 {
			t.Fatalf("%s has mode %v, want 0600", filepath.Base(p), info.Mode().Perm())
		}
	}
}

func TestEnsureRejectsCorruptExistingCA(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, caCertFile), []byte("not a certificate"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, caKeyFile), []byte("not a key"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := Ensure(dir, []string{"localhost"}, false, false); err == nil {
		t.Fatal("a corrupt existing CA must be reported, not silently replaced")
	}
}

func TestEnsureRequiresHosts(t *testing.T) {
	if _, err := Ensure(t.TempDir(), nil, false, false); err == nil {
		t.Fatal("empty host list must fail")
	}
}
