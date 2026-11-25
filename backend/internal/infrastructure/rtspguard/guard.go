// Package rtspguard is a TCP-only RTSP boundary. Downstream decoders never see
// a camera URL. Redirects and absolute off-origin SDP controls fail closed.
package rtspguard

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/bluenviron/gortsplib/v4/pkg/auth"
	"github.com/bluenviron/gortsplib/v4/pkg/base"
)

// AllowLoopbackTargets lets tests point the relay at fake cameras on 127.0.0.1. It is false in
// production: a camera on the server itself is never legitimate, and the relay must not be usable
// to reach services bound to loopback.
var AllowLoopbackTargets = false

// Lease owns one credential mapping. Release is idempotent and closes all sockets.
type Lease struct {
	URL  string
	g    *Guard
	key  string
	done <-chan struct{}
}
type targetLease struct {
	target  *url.URL
	check   func() bool
	expires time.Time
	hard    time.Time
	conns   map[net.Conn]bool
	used    bool
	done    chan struct{}
	cleanup func()
}
type Guard struct {
	mu        sync.Mutex
	targets   map[string]*targetLease
	ln        net.Listener
	advertise string
	done      chan struct{}
	slots     chan struct{}
	period    time.Duration
}

func New(bind, advertise string) (*Guard, error) {
	ln, e := net.Listen("tcp", bind)
	if e != nil {
		return nil, e
	}
	g := &Guard{targets: map[string]*targetLease{}, ln: ln, advertise: advertise, done: make(chan struct{}), slots: make(chan struct{}, 64)}
	if advertise == "" {
		g.advertise = ln.Addr().String()
	}
	g.period = 15 * time.Minute
	if n, e := strconv.Atoi(os.Getenv("RTSP_GUARD_LEASE_SECONDS")); e == nil && n >= 5 && n <= 900 {
		g.period = time.Duration(n) * time.Second
	}
	go g.serve()
	go g.sweep()
	return g, nil
}
func (g *Guard) Close() {
	g.ln.Close()
	select {
	case <-g.done:
		return
	default:
		close(g.done)
	}
	g.mu.Lock()
	keys := []string{}
	for k := range g.targets {
		keys = append(keys, k)
	}
	g.mu.Unlock()
	for _, k := range keys {
		g.release(k)
	}
}
func (l *Lease) Release() { l.g.release(l.key) }
func (l *Lease) OnRelease(fn func()) {
	l.g.mu.Lock()
	v := l.g.targets[l.key]
	if v != nil {
		v.cleanup = fn
	}
	l.g.mu.Unlock()
	if v == nil {
		fn()
	}
}
func (g *Guard) release(key string) {
	g.mu.Lock()
	v := g.targets[key]
	delete(g.targets, key)
	var conns []net.Conn
	var cleanup func()
	if v != nil {
		cleanup = v.cleanup
		for c := range v.conns {
			conns = append(conns, c)
		}
	}
	g.mu.Unlock()
	if v != nil {
		close(v.done)
		for _, c := range conns {
			c.Close()
		}
		if cleanup != nil {
			cleanup()
		}
	}
}
func (g *Guard) sweep() {
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-g.done:
			return
		case now := <-ticker.C:
			g.mu.Lock()
			keys := []string{}
			checks := map[string]func() bool{}
			for k, v := range g.targets {
				if now.After(v.expires) || now.After(v.hard) {
					keys = append(keys, k)
				} else if v.check != nil {
					checks[k] = v.check
				}
			}
			g.mu.Unlock()
			var wg sync.WaitGroup
			for k, check := range checks {
				wg.Add(1)
				go func(key string, valid func() bool) {
					defer wg.Done()
					if !valid() {
						g.release(key)
						return
					}
					// Active media renews in place only after a fresh owner check.
					// No URL/producer/socket replacement and no video interruption.
					g.mu.Lock()
					if v := g.targets[key]; v != nil && len(v.conns) > 0 && time.Until(v.hard) < g.period/2 {
						v.hard = time.Now().Add(g.period)
						v.expires = v.hard
					}
					g.mu.Unlock()
				}(k, check)
			}
			for _, k := range keys {
				wg.Add(1)
				go func(key string) { defer wg.Done(); g.release(key) }(k)
			}
			wg.Wait()
		}
	}
}
func (g *Guard) Register(raw string) (string, error) {
	l, e := g.Lease(raw, nil, 30*time.Second)
	if e != nil {
		return "", e
	}
	return l.URL, nil
}
func (g *Guard) Lease(raw string, check func() bool, ttl time.Duration) (*Lease, error) {
	u, e := url.Parse(raw)
	if e != nil || u.Scheme != "rtsp" || net.ParseIP(u.Hostname()) == nil || !cleanPath(u) {
		return nil, fmt.Errorf("fixed IP RTSP camera required")
	}
	ip := net.ParseIP(u.Hostname())
	if ip.IsLoopback() && !AllowLoopbackTargets {
		return nil, fmt.Errorf("prohibited target")
	}
	if ip.IsUnspecified() || ip.IsMulticast() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || (ip.To4() == nil && ip[0] == 0xfd) || strings.ContainsAny(raw, "\r\n\x00") {
		return nil, fmt.Errorf("prohibited target")
	}
	if !AllowLoopbackTargets && g.isSelf(u) {
		return nil, fmt.Errorf("prohibited target")
	}
	b := make([]byte, 24)
	if _, e = rand.Read(b); e != nil {
		return nil, e
	}
	key := hex.EncodeToString(b)
	if ttl <= 0 || ttl > time.Hour {
		ttl = 30 * time.Second
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if len(g.targets) >= 256 {
		return nil, fmt.Errorf("camera relay busy; try later")
	}
	now := time.Now()
	g.targets[key] = &targetLease{target: u, check: check, expires: now.Add(ttl), hard: now.Add(g.period), conns: map[net.Conn]bool{}, done: make(chan struct{})}
	return &Lease{URL: (&url.URL{Scheme: "rtsp", Host: g.advertise, Path: "/" + key}).String(), g: g, key: key, done: g.targets[key].done}, nil
}

// isSelf reports whether a target points back at the relay's own listener (a relay loop).
func (g *Guard) isSelf(u *url.URL) bool {
	port := u.Port()
	if port == "" {
		port = "554"
	}
	return net.JoinHostPort(u.Hostname(), port) == g.advertise || net.JoinHostPort(u.Hostname(), port) == g.ln.Addr().String()
}

func (g *Guard) serve() {
	for {
		c, e := g.ln.Accept()
		if e != nil {
			return
		}
		select {
		case g.slots <- struct{}{}:
			go func() {
				defer func() { <-g.slots }()
				// A malformed camera response must close one connection, never the whole edge process.
				defer func() {
					if recover() != nil {
						logReject("handler_panic")
						c.Close()
					}
				}()
				g.handle(c)
			}()
		default:
			c.Close()
		}
	}
}
func (g *Guard) handle(down net.Conn) {
	defer down.Close()
	down.SetDeadline(time.Now().Add(15 * time.Second))
	reader := bufio.NewReader(down)
	first, e := readPacket(reader)
	if e != nil {
		if e != io.EOF && !isTeardown(e) {
			logStep("downstream_first_read", e)
		}
		return
	}
	parts := strings.SplitN(string(first), " ", 3)
	if len(parts) != 3 {
		logReject("request_invalid")
		return
	}
	u, e := url.Parse(parts[1])
	if e != nil {
		logReject("request_target_rejected")
		return
	}
	p := strings.SplitN(strings.TrimPrefix(u.Path, "/"), "/", 2)
	if len(p) == 0 {
		return
	}
	key := p[0]
	g.mu.Lock()
	v := g.targets[key]
	if v == nil || time.Now().After(v.expires) || len(v.conns) >= 4 {
		logReject("lease_unavailable")
		g.mu.Unlock()
		return
	}
	target := v.target
	check := v.check
	v.conns[down] = true
	v.used = true
	v.expires = v.hard
	g.mu.Unlock()
	defer func() {
		g.mu.Lock()
		if current := g.targets[key]; current != nil {
			delete(current.conns, down)
			if len(current.conns) == 0 {
				current.expires = time.Now().Add(3 * time.Second)
			}
		}
		g.mu.Unlock()
	}()
	if check != nil && !check() {
		logReject("authorization_rejected")
		g.release(key)
		return
	}
	address := target.Host
	if target.Port() == "" {
		address = net.JoinHostPort(target.Hostname(), "554")
	}
	dialer := net.Dialer{Timeout: 5 * time.Second}
	up, e := dialer.DialContext(context.Background(), "tcp", address)
	if e != nil {
		logReject("upstream_connect_failed")
		return
	}
	defer up.Close()
	// A downstream URL is valid only for this immutable first-target mapping.
	localBase := "rtsp://" + g.advertise + "/" + key
	cleanTarget := *target
	cleanTarget.User = nil
	remoteBase := cleanTarget.String()
	var tracksMu sync.Mutex
	tracks := map[string]string{}
	mapControl := func(raw string) (string, error) {
		u, err := validatedControl(raw, &cleanTarget)
		if err != nil {
			return "", err
		}
		if u.String() == cleanTarget.String() {
			return localBase, nil
		}
		tracksMu.Lock()
		defer tracksMu.Unlock()
		for key, value := range tracks {
			if value == u.String() {
				return localBase + "/" + key, nil
			}
		}
		if len(tracks) >= 32 {
			return "", fmt.Errorf("too many media controls")
		}
		key := fmt.Sprintf("track%d", len(tracks))
		tracks[key] = u.String()
		return localBase + "/" + key, nil
	}
	var authMu sync.Mutex
	var sender *auth.Sender
	var lastRequest []byte
	retried := false
	rewriteRequest := func(data []byte) ([]byte, error) {
		if len(data) > 0 && data[0] == '$' {
			return data, nil
		}
		v := string(data)
		lines := strings.SplitN(v, "\r\n", 2)
		f := strings.SplitN(lines[0], " ", 3)
		if len(f) != 3 {
			return nil, io.ErrUnexpectedEOF
		}
		if f[1] != "*" {
			vurl, e := url.Parse(f[1])
			if e != nil || vurl.Scheme != "rtsp" || vurl.User != nil || vurl.RawQuery != "" || vurl.Fragment != "" || !cleanPath(vurl) || vurl.Host != g.advertise || !(vurl.Path == "/"+key || strings.HasPrefix(vurl.Path, "/"+key+"/")) {
				return nil, fmt.Errorf("off-origin request blocked")
			}
			if vurl.Path == "/"+key || vurl.Path == "/"+key+"/" {
				f[1] = cleanTarget.String()
			} else {
				tracksMu.Lock()
				mapped, ok := tracks[strings.TrimPrefix(vurl.Path, "/"+key+"/")]
				tracksMu.Unlock()
				if !ok {
					return nil, fmt.Errorf("unknown media control")
				}
				f[1] = mapped
			}
			v = strings.Join(f, " ") + "\r\n" + lines[1]
		}
		var req base.Request
		if e := req.Unmarshal(bufio.NewReader(strings.NewReader(v))); e != nil {
			return nil, fmt.Errorf("request parse failed")
		}
		authMu.Lock()
		defer authMu.Unlock()
		if tr := req.Header["Transport"]; len(tr) > 0 && !strings.Contains(strings.Join(tr, ""), "RTP/AVP/TCP") {
			return nil, fmt.Errorf("TCP interleaved transport required")
		}
		delete(req.Header, "Authorization")
		if sender != nil {
			sender.AddAuthorization(&req)
		}
		out, e := req.Marshal()
		lastRequest = out
		retried = false
		return out, e
	}
	data, e := rewriteRequest(first)
	if e != nil {
		logStep("downstream_first_request", e)
		return
	}
	if _, e = up.Write(data); e != nil {
		logReject("upstream_write_failed")
		return
	}
	down.SetDeadline(time.Time{})
	up.SetReadDeadline(time.Now().Add(90 * time.Second))
	done := make(chan struct{}, 2)
	go func() {
		defer func() { done <- struct{}{} }()
		for {
			d, e := readPacket(reader)
			if e != nil {
				return
			}
			d, e = rewriteRequest(d)
			if e != nil {
				logStep("downstream_request", e)
				return
			}
			if _, e = up.Write(d); e != nil {
				return
			}
		}
	}()
	go func() {
		defer func() { done <- struct{}{} }()
		r := bufio.NewReader(up)
		for {
			up.SetReadDeadline(time.Now().Add(90 * time.Second))
			d, e := readPacket(r)
			if e != nil {
				if e != io.EOF && !isTeardown(e) {
					logStep("upstream_read", e)
				}
				return
			}
			if len(d) > 0 && d[0] != '$' {
				var response base.Response
				if response.Unmarshal(bufio.NewReader(bytes.NewReader(d))) != nil {
					logReject("upstream_response_invalid")
					return
				}
				if response.StatusCode == 401 && target.User != nil {
					authMu.Lock()
					if retried {
						logReject("camera_auth_rejected")
						authMu.Unlock()
						return
					}
					pass, _ := target.User.Password()
					se := &auth.Sender{WWWAuth: response.Header["WWW-Authenticate"], User: target.User.Username(), Pass: pass}
					if se.Initialize() != nil {
						logReject("camera_auth_unsupported")
						authMu.Unlock()
						return
					}
					sender = se
					var req base.Request
					if req.Unmarshal(bufio.NewReader(bytes.NewReader(lastRequest))) != nil {
						authMu.Unlock()
						return
					}
					sender.AddAuthorization(&req)
					next, e := req.Marshal()
					retried = true
					authMu.Unlock()
					if e != nil {
						return
					}
					if _, e = up.Write(next); e != nil {
						return
					}
					continue
				}
				d, e = filterResponseMapped(d, remoteBase, localBase, mapControl)
				if e != nil {
					logStep("upstream_response_filter", e)
					return
				}
			}
			if _, e = down.Write(d); e != nil {
				return
			}
		}
	}()
	<-done
}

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
