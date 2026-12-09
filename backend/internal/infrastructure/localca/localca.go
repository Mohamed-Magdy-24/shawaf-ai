// Package localca creates and reuses the Shawaf PC's own certificate authority and the
// server certificate edged serves on its HTTPS listener. It exists so a factory with no
// public PKI can still keep credentials off cleartext HTTP: the operator generates the
// authority once (edged gen-local-ca), sends only ca.crt to each phone, and the app pins
// that authority by its SHA-256 fingerprint.
//
// Generation is idempotent: an existing authority is reused unless ForceCA is set, and
// the server certificate is re-issued only when it is missing, expiring, or no longer
// covers every requested host. Private keys are written 0600 and never leave the PC.
package localca

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	caCertFile     = "ca.crt"
	caKeyFile      = "ca.key"
	serverCertFile = "server.crt"
	serverKeyFile  = "server.key"

	caLifetime     = 10 * 365 * 24 * time.Hour
	serverLifetime = 2 * 365 * 24 * time.Hour
	// reissueWindow is how close to expiry a certificate may be before Ensure replaces it.
	reissueWindow = 30 * 24 * time.Hour
)

// Result reports what Ensure found or created, for the operator-facing log lines.
type Result struct {
	Dir               string
	CAFile            string
	CAKeyFile         string
	ServerCertFile    string
	ServerKeyFile     string
	CAFingerprint     string // SHA-256 of the CA certificate, colon-separated hex
	ServerFingerprint string // SHA-256 of the server certificate, colon-separated hex
	ServerExpires     time.Time
	CreatedCA         bool
	CreatedServer     bool
	ServerDNSNames    []string
	ServerIPAddresses []string
}

// FingerprintSHA256 renders a certificate's DER bytes the way phones and browsers show
// fingerprints: uppercase hex byte pairs separated by colons.
func FingerprintSHA256(der []byte) string {
	sum := sha256.Sum256(der)
	parts := make([]string, len(sum))
	for i, b := range sum {
		parts[i] = strings.ToUpper(hex.EncodeToString([]byte{b}))
	}
	return strings.Join(parts, ":")
}

// Ensure makes dir hold a usable CA and server certificate for hosts, creating or
// re-issuing only what is missing, expiring or no longer covering the requested names.
func Ensure(dir string, hosts []string, forceCA, forceServer bool) (*Result, error) {
	if len(hosts) == 0 {
		return nil, fmt.Errorf("at least one host name or address is required")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, fmt.Errorf("create certificate directory: %w", err)
	}
	res := &Result{
		Dir:            dir,
		CAFile:         filepath.Join(dir, caCertFile),
		CAKeyFile:      filepath.Join(dir, caKeyFile),
		ServerCertFile: filepath.Join(dir, serverCertFile),
		ServerKeyFile:  filepath.Join(dir, serverKeyFile),
	}

	caCert, caKey, err := loadCA(res.CAFile, res.CAKeyFile)
	if err != nil || forceCA {
		if err != nil && !forceCA {
			// A half-written or unreadable pair is not silently trusted or silently
			// replaced: the operator decides, because replacing the CA means every
			// phone must install the new ca.crt.
			if !isNotExist(err) {
				return nil, fmt.Errorf("existing CA in %s is unusable (%v): fix the files or re-run with -force-ca to replace it", dir, err)
			}
		}
		caCert, caKey, err = createCA(res.CAFile, res.CAKeyFile)
		if err != nil {
			return nil, err
		}
		res.CreatedCA = true
		forceServer = true // a new authority must re-issue the server certificate
	}
	res.CAFingerprint = FingerprintSHA256(caCert.Raw)

	serverCert, err := loadServerCert(res.ServerCertFile)
	if err == nil && !forceServer && !needsReissue(serverCert, hosts) {
		res.ServerFingerprint = FingerprintSHA256(serverCert.Raw)
		res.ServerExpires = serverCert.NotAfter
		res.ServerDNSNames = serverCert.DNSNames
		for _, ip := range serverCert.IPAddresses {
			res.ServerIPAddresses = append(res.ServerIPAddresses, ip.String())
		}
		return res, nil
	}
	if err != nil && !isNotExist(err) {
		return nil, fmt.Errorf("existing server certificate is unusable (%v): fix the files or re-run with -force-server", err)
	}
	issued, err := issueServerCert(caCert, caKey, hosts, res.ServerCertFile, res.ServerKeyFile)
	if err != nil {
		return nil, err
	}
	res.CreatedServer = true
	res.ServerFingerprint = FingerprintSHA256(issued.Raw)
	res.ServerExpires = issued.NotAfter
	res.ServerDNSNames = issued.DNSNames
	for _, ip := range issued.IPAddresses {
		res.ServerIPAddresses = append(res.ServerIPAddresses, ip.String())
	}
	return res, nil
}

func isNotExist(err error) bool { return os.IsNotExist(err) }

func needsReissue(cert *x509.Certificate, hosts []string) bool {
	if time.Until(cert.NotAfter) < reissueWindow {
		return true
	}
	for _, h := range hosts {
		if ip := net.ParseIP(h); ip != nil {
			found := false
			for _, have := range cert.IPAddresses {
				if have.Equal(ip) {
					found = true
					break
				}
			}
			if !found {
				return true
			}
		} else {
			found := false
			for _, have := range cert.DNSNames {
				if strings.EqualFold(have, h) {
					found = true
					break
				}
			}
			if !found {
				return true
			}
		}
	}
	return false
}

func randomSerial() (*big.Int, error) {
	limit := new(big.Int).Lsh(big.NewInt(1), 128)
	return rand.Int(rand.Reader, limit)
}

func createCA(certPath, keyPath string) (*x509.Certificate, *ecdsa.PrivateKey, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, fmt.Errorf("generate CA key: %w", err)
	}
	serial, err := randomSerial()
	if err != nil {
		return nil, nil, fmt.Errorf("generate CA serial: %w", err)
	}
	now := time.Now()
	tpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: "Shawaf Local CA", Organization: []string{"Shawaf AI (local)"}},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(caLifetime),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, tpl, &key.PublicKey, key)
	if err != nil {
		return nil, nil, fmt.Errorf("create CA certificate: %w", err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, nil, fmt.Errorf("parse CA certificate: %w", err)
	}
	if err := writePEM(certPath, "CERTIFICATE", der, 0o644); err != nil {
		return nil, nil, err
	}
	if err := writeKey(keyPath, key); err != nil {
		return nil, nil, err
	}
	return cert, key, nil
}

func issueServerCert(caCert *x509.Certificate, caKey *ecdsa.PrivateKey, hosts []string, certPath, keyPath string) (*x509.Certificate, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate server key: %w", err)
	}
	serial, err := randomSerial()
	if err != nil {
		return nil, fmt.Errorf("generate server serial: %w", err)
	}
	tpl := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: hosts[0], Organization: []string{"Shawaf AI (local)"}},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(serverLifetime),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	for _, h := range hosts {
		if ip := net.ParseIP(h); ip != nil {
			tpl.IPAddresses = append(tpl.IPAddresses, ip)
		} else {
			tpl.DNSNames = append(tpl.DNSNames, h)
		}
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, caCert, &key.PublicKey, caKey)
	if err != nil {
		return nil, fmt.Errorf("issue server certificate: %w", err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, fmt.Errorf("parse server certificate: %w", err)
	}
	if err := writePEM(certPath, "CERTIFICATE", der, 0o644); err != nil {
		return nil, err
	}
	if err := writeKey(keyPath, key); err != nil {
		return nil, err
	}
	return cert, nil
}

func loadCA(certPath, keyPath string) (*x509.Certificate, *ecdsa.PrivateKey, error) {
	cert, err := loadServerCert(certPath)
	if err != nil {
		return nil, nil, err
	}
	if !cert.IsCA {
		return nil, nil, fmt.Errorf("%s is not a CA certificate", certPath)
	}
	keyBytes, err := os.ReadFile(keyPath)
	if err != nil {
		return nil, nil, err
	}
	block, _ := pem.Decode(keyBytes)
	if block == nil {
		return nil, nil, fmt.Errorf("%s is not a PEM file", keyPath)
	}
	parsed, err := x509.ParseECPrivateKey(block.Bytes)
	if err != nil {
		return nil, nil, fmt.Errorf("parse CA key: %w", err)
	}
	return cert, parsed, nil
}

func loadServerCert(path string) (*x509.Certificate, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(raw)
	if block == nil || block.Type != "CERTIFICATE" {
		return nil, fmt.Errorf("%s does not hold a PEM certificate", path)
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("parse %s: %w", path, err)
	}
	if time.Now().After(cert.NotAfter) {
		return nil, fmt.Errorf("%s expired on %s", path, cert.NotAfter.Format("2006-01-02"))
	}
	return cert, nil
}

func writeKey(path string, key *ecdsa.PrivateKey) error {
	der, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return fmt.Errorf("encode private key: %w", err)
	}
	return writePEM(path, "EC PRIVATE KEY", der, 0o600)
}

func writePEM(path, blockType string, der []byte, perm os.FileMode) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, perm)
	if err != nil {
		return fmt.Errorf("write %s: %w", path, err)
	}
	defer f.Close()
	// OpenFile keeps the mode of an existing file; tighten keys even on rewrite.
	if err := f.Chmod(perm); err != nil {
		return fmt.Errorf("set permissions on %s: %w", path, err)
	}
	if err := pem.Encode(f, &pem.Block{Type: blockType, Bytes: der}); err != nil {
		return fmt.Errorf("write %s: %w", path, err)
	}
	return nil
}
