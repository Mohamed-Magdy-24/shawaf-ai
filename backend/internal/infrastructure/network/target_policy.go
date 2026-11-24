package network

import (
	"context"
	"fmt"
	"net"
	"net/url"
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
	if isSafeTargetHost(u.Hostname()) != nil {
		return fmt.Errorf("prohibited camera target")
	}
	if u.Scheme != "rtsp" || net.ParseIP(u.Hostname()) == nil {
		return fmt.Errorf("fixed numeric IP and RTSP TCP required; hostnames and RTSPS are not supported")
	}
	return nil
}
