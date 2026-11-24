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
	"strconv"
	"strings"
	"sync"
	"time"
)

type Guard struct {
	mu        sync.RWMutex
	targets   map[string]*url.URL
	checks    map[string]func() bool
	ln        net.Listener
	advertise string
}

func New(bind, advertise string) (*Guard, error) {
	ln, e := net.Listen("tcp", bind)
	if e != nil {
		return nil, e
	}
	g := &Guard{targets: map[string]*url.URL{}, checks: map[string]func() bool{}, ln: ln, advertise: advertise}
	if advertise == "" {
		g.advertise = ln.Addr().String()
	}
	go g.serve()
	return g, nil
}
func (g *Guard) Close()                              { g.ln.Close() }
func (g *Guard) Register(raw string) (string, error) { return g.register(raw, nil) }
func (g *Guard) register(raw string, check func() bool) (string, error) {
	u, e := url.Parse(raw)
	if e != nil || u.Scheme != "rtsp" || net.ParseIP(u.Hostname()) == nil {
		return "", fmt.Errorf("fixed IP RTSP camera required")
	}
	ip := net.ParseIP(u.Hostname())
	if ip.IsUnspecified() || ip.IsMulticast() || ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() || (ip.To4() == nil && ip[0] == 0xfd) || strings.ContainsAny(raw, "\r\n\x00") {
		return "", fmt.Errorf("prohibited target")
	}
	b := make([]byte, 24)
	if _, e = rand.Read(b); e != nil {
		return "", e
	}
	key := hex.EncodeToString(b)
	g.mu.Lock()
	for key, existing := range g.targets {
		if check == nil && g.checks[key] == nil && existing.String() == raw {
			g.mu.Unlock()
			return (&url.URL{Scheme: "rtsp", Host: g.advertise, Path: "/" + key + u.Path, RawQuery: u.RawQuery}).String(), nil
		}
	}
	if len(g.targets) >= 4096 {
		g.mu.Unlock()
		return "", fmt.Errorf("camera relay capacity reached; restart required")
	}
	g.targets[key] = u
	if check != nil {
		g.checks[key] = check
		// Remove unused/expired session capabilities even if no decoder connects.
		go func() {
			ticker := time.NewTicker(10 * time.Second)
			defer ticker.Stop()
			for range ticker.C {
				if !check() {
					g.mu.Lock()
					delete(g.targets, key)
					delete(g.checks, key)
					g.mu.Unlock()
					return
				}
			}
		}()
	}
	g.mu.Unlock()
	return (&url.URL{Scheme: "rtsp", Host: g.advertise, Path: "/" + key + u.Path, RawQuery: u.RawQuery}).String(), nil
}
func (g *Guard) serve() {
	for {
		c, e := g.ln.Accept()
		if e != nil {
			return
		}
		go g.handle(c)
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
	g.mu.RLock()
	target := g.targets[key]
	check := g.checks[key]
	g.mu.RUnlock()
	if target == nil || (check != nil && !check()) {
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
	if check != nil {
		stop := make(chan struct{})
		defer close(stop)
		go func() {
			ticker := time.NewTicker(2 * time.Second)
			defer ticker.Stop()
			for {
				select {
				case <-stop:
					return
				case <-ticker.C:
					if !check() {
						g.mu.Lock()
						delete(g.targets, key)
						delete(g.checks, key)
						g.mu.Unlock()
						up.Close()
						down.Close()
						return
					}
				}
			}
		}()
	}
	// A downstream URL is valid only for this immutable first-target mapping.
	localBase := "rtsp://" + g.advertise + "/" + key
	remoteBase := "rtsp://" + target.Host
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
			if e != nil || vurl.Host != g.advertise || !strings.HasPrefix(vurl.Path, "/"+key) {
				return nil, fmt.Errorf("off-origin request blocked")
			}
			vurl.Host = target.Host
			vurl.User = target.User
			vurl.Path = strings.TrimPrefix(vurl.Path, "/"+key)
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
	for _, l := range strings.Split(body, "\n") {
		if strings.HasPrefix(strings.TrimSpace(l), "a=control:") {
			v := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(l), "a=control:"))
			if strings.Contains(v, "://") && !strings.HasPrefix(v, local+"/") {
				return nil, fmt.Errorf("off-origin SDP control blocked")
			}
		}
	}
	for i, l := range lines {
		lower := strings.ToLower(l)
		if strings.HasPrefix(lower, "location:") {
			return nil, fmt.Errorf("RTSP location blocked")
		}
		if strings.HasPrefix(lower, "content-base:") || strings.HasPrefix(lower, "content-location:") {
			value := strings.TrimSpace(strings.SplitN(l, ":", 2)[1])
			if !strings.HasPrefix(value, remote+"/") {
				return nil, fmt.Errorf("off-origin RTSP base blocked")
			}
			lines[i] = strings.Replace(l, remote, local, 1)
		}
		if strings.HasPrefix(lower, "content-length:") {
			lines[i] = fmt.Sprintf("Content-Length: %d", len(body))
		}
	}
	return []byte(strings.Join(lines, "\r\n") + "\r\n\r\n" + body), nil
}

var singleton *Guard
var singletonMu sync.Mutex

// URL exposes only a random local relay capability, never an external target.
func URL(raw string) (string, error) { return AuthorizedURL(raw, nil) }
func AuthorizedURL(raw string, check func() bool) (string, error) {
	singletonMu.Lock()
	defer singletonMu.Unlock()
	if singleton == nil {
		bind := os.Getenv("RTSP_GUARD_BIND")
		if bind == "" {
			bind = "127.0.0.1:58556"
		}
		g, e := New(bind, os.Getenv("RTSP_GUARD_ADVERTISE"))
		if e != nil {
			return "", e
		}
		singleton = g
	}
	return singleton.register(raw, check)
}
