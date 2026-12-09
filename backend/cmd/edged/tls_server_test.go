package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/config"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/localca"
)

// testTLSAddr is an obscure loopback port so the test never collides with a real stack.
const testTLSAddr = "127.0.0.1:18543"

func testHandler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
}

func TestStartTLSListenerDisabled(t *testing.T) {
	if srv := startTLSListener(&config.Config{}, testHandler()); srv != nil {
		t.Fatal("no certificate configured must mean no TLS listener")
	}
}

func TestStartTLSListenerBadCertificateKeepsDaemonAlive(t *testing.T) {
	cfg := &config.Config{
		HTTPAddr:    ":8080",
		HTTPSAddr:   testTLSAddr,
		TLSCertFile: filepath.Join(t.TempDir(), "missing.crt"),
		TLSKeyFile:  filepath.Join(t.TempDir(), "missing.key"),
	}
	if srv := startTLSListener(cfg, testHandler()); srv != nil {
		t.Fatal("an unusable certificate must not produce a listener")
	}
}

func TestStartTLSListenerServesVerifiedHTTPS(t *testing.T) {
	dir := t.TempDir()
	res, err := localca.Ensure(dir, []string{"localhost"}, false, false)
	if err != nil {
		t.Fatalf("generate certificates: %v", err)
	}
	cfg := &config.Config{
		HTTPAddr:    ":8080",
		HTTPSAddr:   testTLSAddr,
		TLSCertFile: res.ServerCertFile,
		TLSKeyFile:  res.ServerKeyFile,
	}
	srv := startTLSListener(cfg, testHandler())
	if srv == nil {
		t.Fatal("a valid certificate must produce a listener")
	}
	defer srv.Shutdown(context.Background())

	caPEM, err := os.ReadFile(res.CAFile)
	if err != nil {
		t.Fatalf("read CA: %v", err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(caPEM) {
		t.Fatal("CA PEM did not parse into the pool")
	}
	client := &http.Client{
		Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}},
		Timeout:   5 * time.Second,
	}
	// The listener starts in a goroutine; wait for it to accept.
	var resp *http.Response
	for deadline := time.Now().Add(10 * time.Second); time.Now().Before(deadline); {
		resp, err = client.Get("https://localhost:18543/healthz")
		if err == nil {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if err != nil {
		t.Fatalf("verified HTTPS request failed: %v", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK || string(body) != "ok" {
		t.Fatalf("unexpected response: %d %q", resp.StatusCode, body)
	}

	// A client that does not trust the local CA must be refused: the listener serves
	// the local-CA certificate, not a publicly trusted one.
	strict := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12}}, Timeout: 5 * time.Second}
	if _, err := strict.Get("https://localhost:18543/healthz"); err == nil {
		t.Fatal("a client without the local CA must not verify the server certificate")
	}
}
