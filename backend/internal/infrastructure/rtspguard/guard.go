// Package rtspguard is a TCP-only RTSP boundary. Downstream decoders never see
// a camera URL. Redirects and absolute off-origin SDP controls fail closed.
package rtspguard

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"github.com/bluenviron/gortsplib/v4/pkg/auth"
	"github.com/bluenviron/gortsplib/v4/pkg/base"
	"io"
	"net"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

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
	if e != nil || u.Scheme != "rtsp" || net.ParseIP(u.Hostname()) == nil {
		return nil, fmt.Errorf("fixed IP RTSP camera required")
	}
	ip := net.ParseIP(u.Hostname())
	if ip.IsUnspecified() || ip.IsMulticast() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || (ip.To4() == nil && ip[0] == 0xfd) || strings.ContainsAny(raw, "\r\n\x00") {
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
func (g *Guard) serve() {
	for {
		c, e := g.ln.Accept()
		if e != nil {
			return
		}
		select {
		case g.slots <- struct{}{}:
			go func() { defer func() { <-g.slots }(); g.handle(c) }()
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
		return
	}
	parts := strings.SplitN(string(first), " ", 3)
	if len(parts) != 3 {
		return
	}
	u, e := url.Parse(parts[1])
	if e != nil {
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
		return
	}
	defer up.Close()
	// A downstream URL is valid only for this immutable first-target mapping.
	localBase := "rtsp://" + g.advertise + "/" + key
	remoteBase := "rtsp://" + target.Host + target.Path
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
			if e != nil || vurl.Host != g.advertise || !(vurl.Path == "/"+key || strings.HasPrefix(vurl.Path, "/"+key+"/")) {
				return nil, fmt.Errorf("off-origin request blocked")
			}
			vurl.Host = target.Host
			vurl.User = target.User
			vurl.Path = target.Path + strings.TrimPrefix(vurl.Path, "/"+key)
			vurl.RawQuery = target.RawQuery
			f[1] = vurl.String()
			v = strings.Join(f, " ") + "\r\n" + lines[1]
		}
		var req base.Request
		if e := req.Unmarshal(bufio.NewReader(strings.NewReader(v))); e != nil {
			return nil, e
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
		return
	}
	if _, e = up.Write(data); e != nil {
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
				return
			}
			if len(d) > 0 && d[0] != '$' {
				var response base.Response
				if response.Unmarshal(bufio.NewReader(bytes.NewReader(d))) != nil {
					return
				}
				if response.StatusCode == 401 && target.User != nil {
					authMu.Lock()
					if retried {
						authMu.Unlock()
						return
					}
					pass, _ := target.User.Password()
					se := &auth.Sender{WWWAuth: response.Header["WWW-Authenticate"], User: target.User.Username(), Pass: pass}
					if se.Initialize() != nil {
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
				d, e = filterResponse(d, remoteBase, localBase)
				if e != nil {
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
func filterResponse(data []byte, remote, local string) ([]byte, error) {
	s := string(data)
	pair := strings.SplitN(s, "\r\n\r\n", 2)
	if len(pair) != 2 {
		return nil, io.ErrUnexpectedEOF
	}
	lines := strings.Split(pair[0], "\r\n")
	f := strings.Fields(lines[0])
	if len(f) < 2 {
		return nil, io.ErrUnexpectedEOF
	}
	code, _ := strconv.Atoi(f[1])
	if code >= 300 && code < 400 {
		return nil, fmt.Errorf("RTSP redirect blocked")
	}
	// SDP redirects/controls may not send a decoder to another destination.
	body := strings.ReplaceAll(pair[1], remote, local)
	// Strip upstream query tokens after rewriting absolute controls. Relative
	// controls must not carry new query strings or sensitive upstream paths.
	bodyLines := strings.Split(body, "\n")
	for i, l := range bodyLines {
		if strings.HasPrefix(strings.TrimSpace(l), "a=control:") {
			v := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(l), "a=control:"))
			if strings.Contains(v, "://") && strings.HasPrefix(v, local) {
				if q := strings.Index(v, "?"); q >= 0 {
					v = v[:q]
				}
				bodyLines[i] = "a=control:" + v + "\r"
			} else if strings.ContainsAny(v, "?\\") || strings.HasPrefix(v, "/") {
				return nil, fmt.Errorf("unsafe relative control")
			}
		}
	}
	safeLines := []string{}
	for _, line := range bodyLines {
		v := strings.TrimSpace(line)
		if v == "" {
			continue
		}
		if strings.HasPrefix(v, "s=") {
			safeLines = append(safeLines, "s=Camera")
			continue
		}
		if strings.HasPrefix(v, "i=") || strings.HasPrefix(v, "u=") || strings.HasPrefix(v, "e=") || strings.HasPrefix(v, "p=") {
			continue
		}
		if strings.Contains(v, "://") && !strings.HasPrefix(v, "a=control:"+local+"/") {
			return nil, fmt.Errorf("URL-bearing SDP field blocked")
		}
		safeLines = append(safeLines, v)
	}
	body = strings.Join(safeLines, "\r\n")
	if body != "" {
		body += "\r\n"
	}
	for _, l := range strings.Split(body, "\n") {
		if strings.HasPrefix(strings.TrimSpace(l), "a=control:") {
			v := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(l), "a=control:"))
			if strings.Contains(v, "://") && !strings.HasPrefix(v, local+"/") {
				return nil, fmt.Errorf("off-origin SDP control blocked")
			}
		}
	}
	// Forward only protocol fields the downstream decoder needs. Never pass
	// informational or extension headers through from an untrusted camera.
	forwarded := []string{fmt.Sprintf("RTSP/1.0 %d Response", code)}
	for _, line := range lines[1:] {
		parts := strings.SplitN(line, ":", 2)
		if len(parts) != 2 {
			return nil, fmt.Errorf("invalid header")
		}
		name := strings.ToLower(strings.TrimSpace(parts[0]))
		value := strings.TrimSpace(parts[1])
		switch name {
		case "location":
			return nil, fmt.Errorf("RTSP location blocked")
		case "content-base", "content-location":
			if value != remote && !strings.HasPrefix(value, remote+"/") && !strings.HasPrefix(value, remote+"?") {
				return nil, fmt.Errorf("off-origin RTSP base blocked")
			}
			// Use only the relay base, never upstream suffixes or queries.
			forwarded = append(forwarded, parts[0]+": "+local+"/")
		case "content-type":
			if strings.EqualFold(value, "application/sdp") {
				forwarded = append(forwarded, "Content-Type: application/sdp")
			}
		case "cseq":
			if !regexp.MustCompile(`^[0-9]{1,10}$`).MatchString(value) {
				return nil, fmt.Errorf("invalid sequence")
			}
			forwarded = append(forwarded, "CSeq: "+value)
		case "session":
			if !regexp.MustCompile(`^[A-Za-z0-9._~+-]{1,256}(;[ ]*timeout=[0-9]{1,6})?$`).MatchString(value) {
				return nil, fmt.Errorf("invalid session")
			}
			forwarded = append(forwarded, "Session: "+value)
		case "transport":
			if !regexp.MustCompile(`^RTP/AVP/TCP;[A-Za-z0-9=; ,._-]{1,512}$`).MatchString(value) {
				return nil, fmt.Errorf("invalid transport")
			}
			forwarded = append(forwarded, "Transport: "+value)
		case "range":
			if regexp.MustCompile(`^npt=[0-9.now-]*$`).MatchString(value) {
				forwarded = append(forwarded, "Range: "+value)
			}
			// RTP-Info, Server, Content-Title, Content-Description, authentication,
			// extension fields and every other header are deliberately omitted.
		}
	}
	forwarded = append(forwarded, fmt.Sprintf("Content-Length: %d", len(body)))
	lines = forwarded
	return []byte(strings.Join(lines, "\r\n") + "\r\n\r\n" + body), nil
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
