package main

import (
	"log"
	"net/http"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/config"
)

// startTLSListener starts the HTTPS listener next to the plain HTTP one, serving the
// same handler. It returns nil — and the daemon keeps serving plain HTTP — when TLS is
// not configured, and also when the configured certificate cannot be used: a bad
// certificate is an operator error to fix, never a reason to take the API down and lock
// the factory out of its own system. The failure is logged as an ERROR so it cannot be
// missed in the daemon output.
func startTLSListener(cfg *config.Config, handler http.Handler) *http.Server {
	if !cfg.TLSRequested() {
		return nil
	}
	tlsConfig, info, err := cfg.LoadTLSConfig()
	if err != nil {
		log.Printf("[HTTPS] ERROR: TLS listener NOT started: %v", err)
		log.Printf("[HTTPS] Plain HTTP on %s keeps serving. Fix the certificate files and restart edged to enable HTTPS.", cfg.HTTPAddr)
		return nil
	}
	// Same limits as the HTTP server in main.go.
	server := &http.Server{
		Addr:              cfg.HTTPSAddr,
		Handler:           handler,
		TLSConfig:         tlsConfig,
		ReadTimeout:       15 * time.Second,
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    64 << 10,
	}
	go func() {
		log.Printf("[HTTPS] Shawaf AI API & WebSocket listening on %s (TLS, certificate expires %s)",
			cfg.HTTPSAddr, info.NotAfter.Format("2006-01-02"))
		log.Printf("[HTTPS] Certificate SHA-256 fingerprint: %s", info.FingerprintSHA256)
		if err := server.ListenAndServeTLS("", ""); err != nil && err != http.ErrServerClosed {
			log.Printf("[HTTPS] ERROR: TLS listener stopped: %v — plain HTTP on %s keeps serving.", err, cfg.HTTPAddr)
		}
	}()
	return server
}
