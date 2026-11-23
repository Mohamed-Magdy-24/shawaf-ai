package network

import (
	"context"
	"fmt"
	"net"
	"net/url"
	"strings"
)

// ValidateCameraTarget permits ordinary LAN/public/loopback camera addresses,
// but never metadata, link-local, unspecified or multicast targets. Resolve and
// validate every answer, not just the hostname string. Caller must also control
// redirects and DNS rebinding at the actual outbound connection.
func ValidateCameraTarget(ctx context.Context, raw string) error {
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "rtsp" && u.Scheme != "rtsps") || u.Hostname() == "" || u.Fragment != "" {
		return fmt.Errorf("valid RTSP target required")
	}
	if strings.ContainsAny(raw, "\r\n\x00") {
		return fmt.Errorf("control characters prohibited")
	}
	if isSafeTargetHost(u.Hostname()) != nil {
		return fmt.Errorf("prohibited camera target")
	}
	ips, err := net.DefaultResolver.LookupIPAddr(ctx, u.Hostname())
	if err != nil || len(ips) == 0 {
		return fmt.Errorf("camera host could not be resolved")
	}
	for _, ip := range ips {
		if isSafeTargetHost(ip.IP.String()) != nil {
			return fmt.Errorf("prohibited resolved camera target")
		}
	}
	return nil
}
