package config

import (
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"fmt"
	"strings"
	"time"
)

// TLSInfo describes the certificate the HTTPS listener will serve, for the startup log:
// the operator compares the fingerprint with the one the phone shows before trusting it.
type TLSInfo struct {
	FingerprintSHA256 string // colon-separated hex of the leaf certificate
	NotAfter          time.Time
	DNSNames          []string
	IPAddresses       []string
}

// TLSRequested reports whether the operator configured a certificate at all. TLS is
// opt-in: with neither file set, edged serves plain HTTP exactly as before.
func (c *Config) TLSRequested() bool {
	return c.TLSCertFile != "" || c.TLSKeyFile != ""
}

// LoadTLSConfig loads the operator-provided certificate pair. It returns (nil, nil, nil)
// when TLS is not configured. Every other problem — only one file set, an unreadable or
// mismatched pair, an expired certificate — is an error the caller logs loudly while
// keeping the plain HTTP listener up; a bad certificate must never take the daemon down
// or silently serve something else.
func (c *Config) LoadTLSConfig() (*tls.Config, *TLSInfo, error) {
	if !c.TLSRequested() {
		return nil, nil, nil
	}
	if c.TLSCertFile == "" || c.TLSKeyFile == "" {
		return nil, nil, fmt.Errorf("EDGED_TLS_CERT_FILE and EDGED_TLS_KEY_FILE must be set together (cert %q, key %q)", c.TLSCertFile, c.TLSKeyFile)
	}
	pair, err := tls.LoadX509KeyPair(c.TLSCertFile, c.TLSKeyFile)
	if err != nil {
		return nil, nil, fmt.Errorf("load TLS certificate pair: %w", err)
	}
	if len(pair.Certificate) == 0 {
		return nil, nil, fmt.Errorf("TLS certificate file %s holds no certificate", c.TLSCertFile)
	}
	leaf, err := x509.ParseCertificate(pair.Certificate[0])
	if err != nil {
		return nil, nil, fmt.Errorf("parse TLS certificate: %w", err)
	}
	now := time.Now()
	if now.After(leaf.NotAfter) {
		return nil, nil, fmt.Errorf("TLS certificate expired on %s; re-issue it (edged gen-local-ca) or replace the files", leaf.NotAfter.Format("2006-01-02"))
	}
	if now.Before(leaf.NotBefore) {
		return nil, nil, fmt.Errorf("TLS certificate is not valid before %s; check the PC clock", leaf.NotBefore.Format("2006-01-02 15:04"))
	}
	info := &TLSInfo{
		FingerprintSHA256: fingerprintSHA256(leaf.Raw),
		NotAfter:          leaf.NotAfter,
		DNSNames:          leaf.DNSNames,
	}
	for _, ip := range leaf.IPAddresses {
		info.IPAddresses = append(info.IPAddresses, ip.String())
	}
	cfg := &tls.Config{
		Certificates: []tls.Certificate{pair},
		MinVersion:   tls.VersionTLS12,
	}
	return cfg, info, nil
}

// fingerprintSHA256 renders DER bytes as uppercase colon-separated hex, the format the
// mobile app shows when the operator installs the CA (see localca.FingerprintSHA256).
func fingerprintSHA256(der []byte) string {
	sum := sha256.Sum256(der)
	parts := make([]string, len(sum))
	for i, b := range sum {
		parts[i] = strings.ToUpper(hex.EncodeToString([]byte{b}))
	}
	return strings.Join(parts, ":")
}
