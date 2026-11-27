package network

import (
	"context"
	"fmt"
	"net"
	"net/url"
	"strconv"
	"strings"
)

// ValidateCameraTarget requires a fixed numeric IP. Actual decoder connections
// must additionally pass through the redirect-blocking RTSP guard.
func ValidateCameraTarget(ctx context.Context, raw string) error {
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "rtsp" && u.Scheme != "rtsps") || u.Hostname() == "" || u.Fragment != "" {
		return fmt.Errorf("valid RTSP target required")
	}
	if strings.ContainsAny(raw, "\r\n\x00") {
		return fmt.Errorf("control characters prohibited")
	}
	if err := validateTargetAuthorityAndPort(raw, u); err != nil {
		return err
	}
	if isSafeTargetHost(u.Hostname()) != nil {
		return fmt.Errorf("prohibited camera target")
	}
	if u.Scheme != "rtsp" || net.ParseIP(u.Hostname()) == nil {
		return fmt.Errorf("fixed numeric IP and RTSP TCP required; hostnames and RTSPS are not supported")
	}
	return nil
}

// internalServicePorts are services that run next to edged (SSH, databases, edged itself, gRPC, go2rtc,
// Docker API). A camera never listens there, so a probe aimed at one is an internal port scan.
var internalServicePorts = map[int]bool{22: true, 3306: true, 5432: true, 6379: true, 2375: true, 2376: true, 8080: true, 9090: true, 50051: true, 1984: true}

// validateTargetAuthorityAndPort rejects URLs whose host different parsers could read differently
// (more than one '@' in the authority) and ports that are invalid or belong to internal services.
func validateTargetAuthorityAndPort(raw string, u *url.URL) error {
	rest := strings.TrimPrefix(strings.TrimPrefix(raw, u.Scheme+"://"), "//")
	authority := rest
	if i := strings.IndexAny(rest, "/?#"); i >= 0 {
		authority = rest[:i]
	}
	if strings.Count(authority, "@") > 1 || strings.Contains(authority, "\\") {
		return fmt.Errorf("ambiguous camera address")
	}
	if p := u.Port(); p != "" {
		n, err := strconv.Atoi(p)
		if err != nil || n < 1 || n > 65535 || internalServicePorts[n] {
			return fmt.Errorf("prohibited camera port")
		}
	}
	return nil
}
