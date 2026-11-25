package rtspguard

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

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
