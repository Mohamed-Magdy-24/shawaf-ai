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
	"github.com/bluenviron/gortsplib/v4/pkg/auth"
	"github.com/bluenviron/gortsplib/v4/pkg/base"
	"io"
	"log"
	"net"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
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
func readPacket(r *bufio.Reader) ([]byte, error) {
	first, e := r.Peek(1)
	if e != nil {
		return nil, e
	}
	if first[0] == '$' {
		h := make([]byte, 4)
		if _, e = io.ReadFull(r, h); e != nil {
			return nil, e
		}
		n := int(h[2])<<8 | int(h[3])
		b := make([]byte, n)
		_, e = io.ReadFull(r, b)
		return append(h, b...), e
	}
	var header []byte
	length := 0
	for {
		lineBytes, e := r.ReadSlice('\n')
		line := string(lineBytes)
		if e != nil {
			return nil, e
		}
		header = append(header, []byte(line)...)
		if len(header) > 64*1024 {
			return nil, fmt.Errorf("oversized RTSP header")
		}
		if strings.HasPrefix(strings.ToLower(line), "content-length:") {
			length, e = strconv.Atoi(strings.TrimSpace(strings.SplitN(line, ":", 2)[1]))
			if e != nil || length < 0 || length > 2*1024*1024 {
				return nil, fmt.Errorf("invalid RTSP body")
			}
		}
		if line == "\r\n" {
			break
		}
	}
	body := make([]byte, length)
	_, e = io.ReadFull(r, body)
	return append(header, body...), e
}

// cleanPath rejects decoded and multiply encoded traversal rather than cleaning it
// into a different resource. Queries remain camera-owned and are never exposed.
func cleanPath(u *url.URL) bool {
	if u.Fragment != "" {
		return false
	}
	p := u.EscapedPath()
	for i := 0; i < 8; i++ {
		if strings.ContainsAny(p, "\\\r\n\x00") {
			return false
		}
		for _, segment := range strings.Split(p, "/") {
			if segment == "." || segment == ".." {
				return false
			}
		}
		next, err := url.PathUnescape(p)
		if err != nil {
			return false
		}
		if next == p {
			return true
		}
		p = next
	}
	return false
}
func sameRTSPOrigin(a, b *url.URL) bool {
	port := func(u *url.URL) string {
		if u.Port() == "" {
			return "554"
		}
		return u.Port()
	}
	return a.Scheme == "rtsp" && b.Scheme == "rtsp" && net.ParseIP(a.Hostname()) != nil && net.ParseIP(a.Hostname()).Equal(net.ParseIP(b.Hostname())) && port(a) == port(b)
}
func validatedControl(raw string, remote *url.URL) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || !cleanPath(u) || strings.ContainsAny(raw, "\r\n\x00") {
		return nil, fmt.Errorf("unsafe media control")
	}
	if !u.IsAbs() {
		if strings.HasPrefix(raw, "/") || u.Host != "" || u.RawQuery != "" {
			return nil, fmt.Errorf("unsafe relative control")
		}
		if remote.RawQuery != "" {
			// Dahua/Hikvision-style cameras address a track as the full base URL,
			// query included, followed by "/trackID=N". Resolving it as a path
			// ("/cam/realmonitor/trackID=0?channel=1") names a resource the camera
			// does not have and SETUP fails without any parser error.
			if strings.ContainsAny(raw, "?#") || strings.HasPrefix(raw, "/") {
				return nil, fmt.Errorf("unsafe relative control")
			}
			u = &url.URL{Scheme: remote.Scheme, Host: remote.Host, Path: remote.Path, RawQuery: strings.TrimSuffix(remote.RawQuery, "/") + "/" + strings.TrimPrefix(raw, "./")}
		} else {
			base := *remote
			base.Path = strings.TrimSuffix(base.Path, "/") + "/"
			base.RawQuery = ""
			u = base.ResolveReference(u)
		}
	}
	basePath := strings.TrimSuffix(remote.Path, "/")
	if !sameRTSPOrigin(u, remote) || !(u.Path == remote.Path || u.Path == basePath || strings.HasPrefix(u.Path, basePath+"/")) {
		return nil, fmt.Errorf("off-origin media control")
	}
	u.Host = remote.Host
	return u, nil
}

var sequencePattern = regexp.MustCompile(`^[0-9]{1,10}$`)
var sessionPattern = regexp.MustCompile(`^[A-Za-z0-9._~+-]{1,256}(;[ ]*timeout=[0-9]{1,6})?$`)
var channelPattern = regexp.MustCompile(`^[0-9]{1,3}(-[0-9]{1,3})?$`)
var ssrcPattern = regexp.MustCompile(`^[A-Fa-f0-9]{1,8}$`)
var rangePattern = regexp.MustCompile(`^npt=[0-9.now-]*$`)

func safeTransport(value string) (string, error) {
	parts := strings.Split(value, ";")
	profile := strings.TrimSpace(parts[0])
	if (profile != "RTP/AVP/TCP" && profile != "RTP/AVP") || len(value) > 1024 {
		return "", fmt.Errorf("invalid transport")
	}
	out := []string{"RTP/AVP/TCP"}
	hasInterleaved := false
	for _, part := range parts[1:] {
		p := strings.SplitN(strings.TrimSpace(part), "=", 2)
		name := strings.ToLower(p[0])
		if len(p) == 1 && name == "unicast" {
			out = append(out, "unicast")
			continue
		}
		if len(p) != 2 {
			continue
		}
		switch name {
		case "source", "destination": // Neither address is needed for interleaved TCP.
			continue
		case "interleaved":
			if !channelPattern.MatchString(p[1]) {
				return "", fmt.Errorf("invalid channels")
			}
			hasInterleaved = true
			out = append(out, "interleaved="+p[1])
		case "ssrc":
			if !ssrcPattern.MatchString(p[1]) {
				return "", fmt.Errorf("invalid SSRC")
			}
			out = append(out, "ssrc="+p[1])
		case "mode":
			if !strings.EqualFold(p[1], "play") && !strings.EqualFold(p[1], "\"play\"") {
				return "", fmt.Errorf("invalid mode")
			}
			out = append(out, "mode=play")
		default:
			continue // Unknown vendor fields are ignored, never forwarded.
		}
	}
	if profile == "RTP/AVP" && !hasInterleaved {
		return "", fmt.Errorf("TCP interleaved transport required")
	}
	return strings.Join(out, ";"), nil
}
func filterResponse(data []byte, remote, local string) ([]byte, error) {
	return filterResponseMapped(data, remote, local, func(raw string) (string, error) {
		r, err := url.Parse(remote)
		if err != nil {
			return "", err
		}
		u, err := validatedControl(raw, r)
		if err != nil {
			return "", err
		}
		return local + strings.TrimPrefix(u.Path, strings.TrimSuffix(r.Path, "/")), nil
	})
}
func filterResponseMapped(data []byte, remote, local string, mapControl func(string) (string, error)) ([]byte, error) {
	pair := strings.SplitN(string(data), "\r\n\r\n", 2)
	if len(pair) != 2 {
		return nil, io.ErrUnexpectedEOF
	}
	lines := strings.Split(pair[0], "\r\n")
	f := strings.Fields(lines[0])
	if len(f) < 2 {
		return nil, io.ErrUnexpectedEOF
	}
	code, err := strconv.Atoi(f[1])
	if err != nil || code < 100 || code > 599 {
		return nil, fmt.Errorf("invalid status")
	}
	if code >= 300 && code < 400 {
		return nil, fmt.Errorf("RTSP redirect blocked")
	}
	forwarded := []string{fmt.Sprintf("RTSP/1.0 %d Response", code)}
	isSDP := false
	for _, line := range lines[1:] {
		parts := strings.SplitN(line, ":", 2)
		if len(parts) != 2 {
			return nil, fmt.Errorf("invalid header")
		}
		name, value := strings.ToLower(strings.TrimSpace(parts[0])), strings.TrimSpace(parts[1])
		switch name {
		case "location":
			return nil, fmt.Errorf("RTSP location blocked")
		case "content-base", "content-location":
			r, err := url.Parse(remote)
			if err != nil {
				return nil, err
			}
			if _, err = validatedControl(value, r); err != nil {
				return nil, err
			}
			forwarded = append(forwarded, name+": "+local+"/")
		case "content-type":
			if strings.EqualFold(strings.TrimSpace(strings.SplitN(value, ";", 2)[0]), "application/sdp") {
				isSDP = true
			}
		case "cseq":
			if !sequencePattern.MatchString(value) {
				return nil, fmt.Errorf("invalid sequence")
			}
			forwarded = append(forwarded, "CSeq: "+value)
		case "session":
			if !sessionPattern.MatchString(value) {
				return nil, fmt.Errorf("invalid session")
			}
			forwarded = append(forwarded, "Session: "+value)
		case "transport":
			v, err := safeTransport(value)
			if err != nil {
				return nil, err
			}
			forwarded = append(forwarded, "Transport: "+v)
		case "range":
			if rangePattern.MatchString(value) {
				forwarded = append(forwarded, "Range: "+value)
			}
		}
	}
	body := ""
	if isSDP {
		forwarded = append(forwarded, "Content-Type: application/sdp")
		for _, line := range strings.Split(pair[1], "\n") {
			v := strings.TrimSpace(line)
			low := strings.ToLower(v)
			if v == "" {
				continue
			}
			if len(v) < 2 || v[1] != '=' {
				return nil, fmt.Errorf("invalid SDP")
			}
			switch low[:2] {
			case "s=":
				v = "s=Camera"
			case "o=":
				v = "o=- 0 0 IN IP4 0.0.0.0"
			case "c=":
				v = "c=IN IP4 0.0.0.0"
			case "i=", "u=", "e=", "p=":
				continue
			case "a=":
				name := strings.SplitN(low[2:], ":", 2)[0]
				switch name {
				case "control":
					if !strings.Contains(v, ":") {
						return nil, fmt.Errorf("invalid control")
					}
					raw := strings.TrimSpace(strings.SplitN(v, ":", 2)[1])
					if raw == "*" {
						v = "a=control:*"
					} else {
						mapped, err := mapControl(raw)
						if err != nil {
							return nil, err
						}
						v = "a=control:" + mapped
					}
				case "rtpmap", "fmtp", "range", "framerate", "framesize", "sendonly", "recvonly", "sendrecv", "inactive":
				default:
					continue
				}
			case "v=", "t=", "m=", "b=":
			default:
				continue
			}
			if strings.Contains(v, "://") && !strings.HasPrefix(v, "a=control:"+local) {
				return nil, fmt.Errorf("URL-bearing SDP field blocked")
			}
			body += v + "\r\n"
		}
	}
	forwarded = append(forwarded, fmt.Sprintf("Content-Length: %d", len(body)))
	return []byte(strings.Join(forwarded, "\r\n") + "\r\n\r\n" + body), nil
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
