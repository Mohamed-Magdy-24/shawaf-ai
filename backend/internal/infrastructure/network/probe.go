package network

import (
	"bytes"
	"context"
	"fmt"
	"image/png"
	"net"
	"net/url"
	"os/exec"
	"strings"
	"time"

	"github.com/bluenviron/gortsplib/v4"
	"github.com/bluenviron/gortsplib/v4/pkg/base"
	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/rtspguard"
)

type ProbeStages struct {
	DNSResolved     bool `json:"dns_resolved"`
	TCPConnected    bool `json:"tcp_connected"`
	RTSPAuthOK      bool `json:"rtsp_auth_ok"`
	StreamDescribed bool `json:"stream_described"`
	FrameDecoded    bool `json:"frame_decoded"`
}
type StreamInfo struct {
	Codec  string   `json:"codec"`
	Width  int      `json:"width"`
	Height int      `json:"height"`
	FPS    *float64 `json:"fps"`
}
type ProbeData struct {
	Stages         ProbeStages        `json:"stages"`
	FailedStage    *string            `json:"failed_stage"`
	ErrorCode      *string            `json:"error_code"`
	ErrorMessage   *string            `json:"error_message"`
	StreamInfo     *StreamInfo        `json:"stream_info"`
	ProbeLatencyMs float64            `json:"probe_latency_ms"`
	StageLatencyMs map[string]float64 `json:"stage_latency_ms"`
}
type ProbeResult struct {
	Reachable    bool       `json:"reachable"`
	SanitizedURL string     `json:"sanitized_url"`
	LatencyMs    float64    `json:"latency_ms"`
	RTSPStatus   string     `json:"rtsp_status,omitempty"`
	Error        string     `json:"error,omitempty"`
	Data         *ProbeData `json:"data"`
}

// isIPv6UniqueLocal reports fc00::/7 (the whole IPv6 unique-local range, not only fd00::).
func isIPv6UniqueLocal(ip net.IP) bool {
	return ip.To4() == nil && len(ip) == net.IPv6len && ip[0]&0xfe == 0xfc
}

// AllowLoopbackTargets lets tests point probes at local fake servers. It is false in production,
// where a loopback target is never a real camera and would expose services inside the container.
var AllowLoopbackTargets = false

func isSafeTargetHost(host string) error {
	h := strings.ToLower(strings.TrimSpace(host))
	if h == "" || h == "metadata.google.internal" || (h == "localhost" && !AllowLoopbackTargets) {
		return fmt.Errorf("prohibited target")
	}
	if ip := net.ParseIP(h); ip != nil && (ip.IsUnspecified() || (ip.IsLoopback() && !AllowLoopbackTargets) || ip.IsMulticast() || isNAT64(ip) || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || isIPv6UniqueLocal(ip)) {
		return fmt.Errorf("prohibited target")
	}
	return nil
}

// TestRTSPConnection verifies real protocol stages. A frame is successful only
// after ffmpeg returns a PNG that Go can decode. No fabricated stream metadata.
func TestRTSPConnection(parent context.Context, raw string, timeout time.Duration) (res *ProbeResult) {
	if timeout <= 0 {
		timeout = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	start := time.Now()
	stageStart := start
	res = &ProbeResult{SanitizedURL: ports.SanitizeRTSPURL(raw), Data: &ProbeData{StageLatencyMs: map[string]float64{}}}
	defer func() {
		res.LatencyMs = float64(time.Since(start).Microseconds()) / 1000
		res.Data.ProbeLatencyMs = res.LatencyMs
	}()
	mark := func(stage string) {
		res.Data.StageLatencyMs[stage] = float64(time.Since(stageStart).Microseconds()) / 1000
		stageStart = time.Now()
	}
	fail := func(stage, code, msg string) *ProbeResult {
		mark(stage)
		res.Data.FailedStage = &stage
		res.Data.ErrorCode = &code
		res.Data.ErrorMessage = &msg
		res.Error = msg
		return res
	}
	if ValidateCameraTarget(ctx, raw) != nil {
		return fail("dns_resolved", "SSRF_BLOCKED", "Invalid, unresolved or prohibited camera target")
	}
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || (u.Scheme != "rtsp" && u.Scheme != "rtsps") {
		return fail("dns_resolved", "INVALID_URL", "A valid RTSP URL is required")
	}
	if isSafeTargetHost(u.Hostname()) != nil {
		return fail("dns_resolved", "SSRF_BLOCKED", "Target address is prohibited")
	}
	ips, err := net.DefaultResolver.LookupIPAddr(ctx, u.Hostname())
	if err != nil || len(ips) == 0 {
		return fail("dns_resolved", "DNS_FAILED", "Backend could not resolve the camera host")
	}
	for _, ip := range ips {
		if isSafeTargetHost(ip.IP.String()) != nil {
			return fail("dns_resolved", "SSRF_BLOCKED", "Resolved target is prohibited")
		}
	}
	res.Data.Stages.DNSResolved = true
	mark("dns_resolved")
	port := u.Port()
	if port == "" {
		port = "554"
		if u.Scheme == "rtsps" {
			port = "322"
		}
	}
	address := net.JoinHostPort(ips[0].IP.String(), port)
	dialer := &net.Dialer{Timeout: timeout}
	conn, err := dialer.DialContext(ctx, "tcp", address)
	if err != nil {
		return fail("tcp_connected", "TCP_FAILED", "Backend cannot reach camera TCP port; check routing/firewall/port")
	}
	conn.Close()
	res.Data.Stages.TCPConnected = true
	mark("tcp_connected")
	transport := gortsplib.TransportTCP
	client := &gortsplib.Client{OnResponse: func(res *base.Response) {
		if res.StatusCode >= 300 && res.StatusCode < 400 {
			delete(res.Header, "Location")
		}
	}, Transport: &transport, ReadTimeout: timeout, WriteTimeout: timeout, DialContext: func(_ context.Context, network, _ string) (net.Conn, error) {
		return dialer.DialContext(ctx, network, address)
	}}
	if err = client.Start(u.Scheme, u.Host); err != nil {
		return fail("rtsp_auth_ok", "RTSP_FAILED", "Could not initialize RTSP session")
	}
	defer client.Close()
	done := make(chan struct{})
	defer close(done)
	go func() {
		select {
		case <-ctx.Done():
			client.Close()
		case <-done:
		}
	}()
	bu, err := base.ParseURL(raw)
	if err != nil {
		return fail("rtsp_auth_ok", "INVALID_URL", "Invalid RTSP URL")
	}
	desc, response, err := client.Describe(bu)
	if response != nil {
		res.RTSPStatus = fmt.Sprint(response.StatusCode)
	}
	if err != nil {
		if response != nil && (response.StatusCode == 401 || response.StatusCode == 403) {
			return fail("rtsp_auth_ok", "AUTH_REJECTED", "Camera rejected runtime credentials")
		}
		return fail("stream_described", "DESCRIBE_FAILED", "RTSP DESCRIBE failed; check selected path, channel and camera permissions")
	}
	res.Data.Stages.RTSPAuthOK = true
	mark("rtsp_auth_ok")
	codec := ""
	for _, m := range desc.Medias {
		if string(m.Type) == "video" && len(m.Formats) > 0 {
			codec = m.Formats[0].Codec()
			break
		}
	}
	if codec == "" {
		return fail("stream_described", "NO_VIDEO", "SDP has no video track")
	}
	res.Data.Stages.StreamDescribed = true
	mark("stream_described")
	// Pin ffmpeg to the already-validated IP too, avoiding a second DNS lookup.
	pinned := *u
	pinned.Host = address
	lease, e := rtspguard.NewLease(pinned.String(), nil, 30*time.Second)
	if e != nil {
		return fail("frame_decoded", "GUARD_FAILED", "Camera guard unavailable")
	}
	defer lease.Release()
	guarded := lease.URL
	var stdout bytes.Buffer
	cmd := exec.CommandContext(ctx, "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-protocol_whitelist", "rtsp,rtsps,tcp,tls,rtp,udp", "-rtsp_transport", "tcp", "-i", guarded, "-map", "0:v:0", "-frames:v", "1", "-an", "-f", "image2pipe", "-vcodec", "png", "pipe:1")
	cmd.Stdout = &stdout
	if err = cmd.Run(); err != nil {
		return fail("frame_decoded", "DECODE_FAILED", "No frame decoded over RTSP TCP within timeout; check stream/codec or backend ffmpeg installation")
	}
	img, err := png.DecodeConfig(bytes.NewReader(stdout.Bytes()))
	if err != nil {
		return fail("frame_decoded", "INVALID_FRAME", "Decoder did not return a valid video frame")
	}
	res.Data.Stages.FrameDecoded = true
	mark("frame_decoded")
	res.Reachable = true
	res.Data.StreamInfo = &StreamInfo{Codec: codec, Width: img.Width, Height: img.Height}
	return res
}

// isNAT64 reports the 64:ff9b::/96 prefix, which can wrap a prohibited IPv4 address such as 169.254.169.254.
func isNAT64(ip net.IP) bool {
	return len(ip) == net.IPv6len && ip.To4() == nil && ip[0] == 0x00 && ip[1] == 0x64 && ip[2] == 0xff && ip[3] == 0x9b &&
		func() bool {
			for _, b := range ip[4:12] {
				if b != 0 {
					return false
				}
			}
			return true
		}()
}
