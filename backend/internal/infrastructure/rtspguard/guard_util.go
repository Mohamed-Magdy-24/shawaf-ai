package rtspguard

import (
	"errors"
	"io"
	"log"
	"net"
	"os"
	"strings"
	"sync"
	"time"
)

// Only fixed reason codes can enter relay diagnostics. Never log errors from
// URL/protocol parsers directly: they can embed the camera's private data.
func logStep(step string, err error) {
	log.Printf("[RTSPGuard] rejected step=%s reason=%s", step, rejectionCode(err))
}

// isTeardown is true for errors caused by this relay closing its own sockets
// (client left, lease released): those are normal and must not look like faults.
func isTeardown(err error) bool {
	if errors.Is(err, net.ErrClosed) || errors.Is(err, io.ErrClosedPipe) {
		return true
	}
	return strings.Contains(err.Error(), "connection reset by peer")
}
func logReject(code string) { log.Printf("[RTSPGuard] rejected reason=%s", code) }
func rejectionCode(err error) string {
	if err == nil {
		return "protocol_invalid"
	}
	if errors.Is(err, io.ErrUnexpectedEOF) {
		return "packet_truncated"
	}
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		return "io_timeout"
	}
	switch err.Error() {
	case "off-origin request blocked", "unknown media control":
		return "request_target_rejected"
	case "unsafe media control", "unsafe relative control", "off-origin media control":
		return "sdp_control_rejected"
	case "too many media controls":
		return "sdp_control_limit"
	case "RTSP redirect blocked", "RTSP location blocked":
		return "redirect_rejected"
	case "invalid transport", "invalid channels", "invalid SSRC", "invalid mode", "TCP interleaved transport required":
		return "transport_rejected"
	case "invalid SDP", "invalid control", "URL-bearing SDP field blocked":
		return "sdp_invalid"
	case "request parse failed":
		return "request_parse_failed"
	case "invalid sequence", "invalid session", "invalid status", "invalid header":
		return "response_header_invalid"
	case "oversized RTSP header", "invalid RTSP body":
		return "packet_size_invalid"
	default:
		return "protocol_invalid"
	}
}

var singleton *Guard
var singletonMu sync.Mutex

func NewLease(raw string, check func() bool, ttl time.Duration) (*Lease, error) {
	singletonMu.Lock()
	defer singletonMu.Unlock()
	if singleton == nil {
		bind := os.Getenv("RTSP_GUARD_BIND")
		if bind == "" {
			bind = "127.0.0.1:58556"
		}
		g, e := New(bind, os.Getenv("RTSP_GUARD_ADVERTISE"))
		if e != nil {
			return nil, e
		}
		singleton = g
	}
	return singleton.Lease(raw, check, ttl)
}
func URL(raw string) (string, error) {
	l, e := NewLease(raw, nil, 30*time.Second)
	if e != nil {
		return "", e
	}
	return l.URL, nil
}

func (l *Lease) Done() <-chan struct{} { return l.done }
