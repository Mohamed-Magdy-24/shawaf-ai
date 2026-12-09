package main

import (
	"flag"
	"fmt"
	"net"
	"os"
	"strings"

	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/localca"
)

// genLocalCA implements `edged gen-local-ca`: creates (or reuses) the PC's local
// certificate authority and the server certificate for the HTTPS listener, in the
// directory the deploy wiring mounts as /certs. It prints the CA fingerprint in the
// form the phone shows, so the operator can compare the two before trusting it.
//
// Only ca.crt ever leaves this PC. ca.key can mint a certificate for any name the
// phones trust, so it stays here, mode 0600.
func genLocalCA(args []string) int {
	fs := flag.NewFlagSet("gen-local-ca", flag.ContinueOnError)
	dir := fs.String("dir", "certs", "directory holding ca.crt/ca.key/server.crt/server.key")
	hostsFlag := fs.String("hosts", "", "comma-separated DNS names and IP addresses the server certificate must cover (default: this machine's name, localhost, 127.0.0.1, ::1)")
	forceCA := fs.Bool("force-ca", false, "replace the CA itself (every phone must install the new ca.crt afterwards)")
	forceServer := fs.Bool("force-server", false, "re-issue the server certificate even if the current one still fits")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	hosts := splitHosts(*hostsFlag)
	if len(hosts) == 0 {
		hosts = defaultHosts()
	}
	res, err := localca.Ensure(*dir, hosts, *forceCA, *forceServer)
	if err != nil {
		fmt.Fprintf(os.Stderr, "gen-local-ca: %v\n", err)
		return 1
	}

	switch {
	case res.CreatedCA:
		fmt.Printf("Created a new local CA in %s\n", res.Dir)
	case res.CreatedServer:
		fmt.Printf("Re-issued the server certificate in %s (CA unchanged)\n", res.Dir)
	default:
		fmt.Printf("Existing certificates in %s are still valid; nothing changed.\n", res.Dir)
	}
	fmt.Printf("Server certificate covers: %s (expires %s)\n",
		strings.Join(append(append([]string{}, res.ServerDNSNames...), res.ServerIPAddresses...), ", "),
		res.ServerExpires.Format("2006-01-02"))
	fmt.Println()
	fmt.Println("CA certificate to install on each phone: " + res.CAFile)
	fmt.Println("CA SHA-256 fingerprint (the phone must show exactly this):")
	fmt.Println("  " + res.CAFingerprint)
	fmt.Println("Never copy ca.key or server.key off this PC.")
	return 0
}

func splitHosts(csv string) []string {
	var out []string
	for _, h := range strings.Split(csv, ",") {
		if h = strings.TrimSpace(h); h != "" {
			out = append(out, h)
		}
	}
	return out
}

func defaultHosts() []string {
	hosts := []string{"localhost", "127.0.0.1", "::1"}
	if name, err := os.Hostname(); err == nil && name != "" {
		hosts = append(hosts, name)
	}
	// The PC's LAN addresses, so a certificate made without -hosts still covers the
	// address the phones actually dial. Best effort: extra names never hurt.
	if addrs, err := net.InterfaceAddrs(); err == nil {
		for _, a := range addrs {
			if ipNet, ok := a.(*net.IPNet); ok && ipNet.IP.IsPrivate() {
				hosts = append(hosts, ipNet.IP.String())
			}
		}
	}
	return hosts
}
