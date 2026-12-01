// Package onvif asks a camera or NVR what streams it offers, over the ONVIF Profile S/T SOAP calls
// (GetSystemDateAndTime, GetDeviceInformation, GetCapabilities, GetProfiles, GetStreamUri).
// It only reads. The camera host must already have passed the camera-target policy; every address the
// camera answers with is forced back to that host, so a camera cannot point the server at another machine.
package onvif

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const (
	maxResponseBytes = 2 << 20
	maxProfiles      = 32
	defaultPath      = "/onvif/device_service"
	fallbackMedia    = "/onvif/media_service"
)

// ErrAuth means the camera refused the user name or password.
var ErrAuth = errors.New("onvif: camera refused the credentials")

// Device is what the camera says about itself.
type Device struct {
	Manufacturer string `json:"manufacturer"`
	Model        string `json:"model"`
	Firmware     string `json:"firmware"`
}

// Stream is one media profile of the camera with the RTSP address to use for it.
type Stream struct {
	Profile  string `json:"profile"`
	Name     string `json:"name"`
	Codec    string `json:"codec"`
	Width    int    `json:"width"`
	Height   int    `json:"height"`
	RTSPPath string `json:"rtsp_path"` // path and query only; the host and port are the ones the operator typed
	RTSPPort int    `json:"rtsp_port"`
}

// Result is the answer of one discovery.
type Result struct {
	Device  Device   `json:"device"`
	Streams []Stream `json:"streams"`
}

// Client talks to one camera.
type Client struct {
	Host     string // numeric IP
	Port     int    // ONVIF HTTP port, usually 80
	Username string
	Password string
	HTTP     *http.Client
	Now      func() time.Time
}

// NewClient builds a client that never follows redirects and gives up after the timeout.
func NewClient(host string, port int, user, pass string, timeout time.Duration) *Client {
	return &Client{Host: host, Port: port, Username: user, Password: pass, Now: time.Now,
		HTTP: &http.Client{Timeout: timeout, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
}

func (c *Client) base() string {
	return "http://" + net.JoinHostPort(c.Host, fmt.Sprint(c.Port))
}

// Discover reads the device, finds the media service and lists every profile with its stream address.
func (c *Client) Discover(ctx context.Context) (*Result, error) {
	offset := c.clockOffset(ctx)
	devURL := c.base() + defaultPath
	var res Result

	var info struct {
		Manufacturer string `xml:"Body>GetDeviceInformationResponse>Manufacturer"`
		Model        string `xml:"Body>GetDeviceInformationResponse>Model"`
		Firmware     string `xml:"Body>GetDeviceInformationResponse>FirmwareVersion"`
	}
	if err := c.call(ctx, devURL, offset, `<tds:GetDeviceInformation xmlns:tds="http://www.onvif.org/ver10/device/wsdl"/>`, &info); err != nil {
		return nil, err
	}
	res.Device = Device{info.Manufacturer, info.Model, info.Firmware}

	mediaURL := c.base() + fallbackMedia
	var caps struct {
		XAddr string `xml:"Body>GetCapabilitiesResponse>Capabilities>Media>XAddr"`
	}
	if err := c.call(ctx, devURL, offset, `<tds:GetCapabilities xmlns:tds="http://www.onvif.org/ver10/device/wsdl"><tds:Category>Media</tds:Category></tds:GetCapabilities>`, &caps); err == nil && caps.XAddr != "" {
		if u, perr := c.pinned(caps.XAddr); perr == nil {
			mediaURL = u
		}
	}

	var profiles struct {
		Profiles []struct {
			Token   string `xml:"token,attr"`
			Name    string `xml:"Name"`
			Encoder struct {
				Encoding   string `xml:"Encoding"`
				Resolution struct {
					Width  int `xml:"Width"`
					Height int `xml:"Height"`
				} `xml:"Resolution"`
			} `xml:"VideoEncoderConfiguration"`
		} `xml:"Body>GetProfilesResponse>Profiles"`
	}
	if err := c.call(ctx, mediaURL, offset, `<trt:GetProfiles xmlns:trt="http://www.onvif.org/ver10/media/wsdl"/>`, &profiles); err != nil {
		return nil, err
	}
	for i, p := range profiles.Profiles {
		if i >= maxProfiles || p.Token == "" {
			break
		}
		var uri struct {
			URI string `xml:"Body>GetStreamUriResponse>MediaUri>Uri"`
		}
		body := `<trt:GetStreamUri xmlns:trt="http://www.onvif.org/ver10/media/wsdl" xmlns:tt="http://www.onvif.org/ver10/schema"><trt:StreamSetup><tt:Stream>RTP-Unicast</tt:Stream><tt:Transport><tt:Protocol>RTSP</tt:Protocol></tt:Transport></trt:StreamSetup><trt:ProfileToken>` + xmlEscape(p.Token) + `</trt:ProfileToken></trt:GetStreamUri>`
		if err := c.call(ctx, mediaURL, offset, body, &uri); err != nil {
			continue // one broken profile must not hide the others
		}
		path, port, ok := rtspPathAndPort(uri.URI)
		if !ok {
			continue
		}
		res.Streams = append(res.Streams, Stream{Profile: p.Token, Name: p.Name, Codec: NormaliseCodec(p.Encoder.Encoding),
			Width: p.Encoder.Resolution.Width, Height: p.Encoder.Resolution.Height, RTSPPath: path, RTSPPort: port})
	}
	if len(res.Streams) == 0 {
		return nil, errors.New("onvif: the camera lists no usable stream")
	}
	return &res, nil
}

// NormaliseCodec maps what ONVIF calls an encoding to the names the rest of the app uses.
func NormaliseCodec(enc string) string {
	switch strings.ToUpper(strings.ReplaceAll(strings.TrimSpace(enc), ".", "")) {
	case "H264":
		return "H264"
	case "H265", "HEVC":
		return "H265"
	case "JPEG", "MJPEG":
		return "MJPEG"
	}
	return strings.ToUpper(strings.TrimSpace(enc))
}

// pinned keeps the path of an address the camera gave but forces its host to the one the operator typed.
func (c *Client) pinned(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http") || u.Path == "" {
		return "", errors.New("unusable service address")
	}
	return c.base() + u.EscapedPath(), nil
}

// rtspPathAndPort returns the path+query and port of a camera's RTSP address. The host is dropped on purpose.
func rtspPathAndPort(raw string) (string, int, bool) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "rtsp" || strings.ContainsAny(raw, "\r\n\x00 ") {
		return "", 0, false
	}
	port := 554
	if p := u.Port(); p != "" {
		n := 0
		if _, e := fmt.Sscanf(p, "%d", &n); e != nil || n < 1 || n > 65535 {
			return "", 0, false
		}
		port = n
	}
	path := u.EscapedPath()
	if path == "" {
		path = "/"
	}
	if u.RawQuery != "" {
		path += "?" + u.RawQuery
	}
	return path, port, true
}

// clockOffset is camera time minus our time. Cameras reject a signed request when the clocks differ by much,
// and GetSystemDateAndTime is allowed without credentials. A failure means no correction.
func (c *Client) clockOffset(ctx context.Context) time.Duration {
	var out struct {
		Y  int `xml:"Body>GetSystemDateAndTimeResponse>SystemDateAndTime>UTCDateTime>Date>Year"`
		M  int `xml:"Body>GetSystemDateAndTimeResponse>SystemDateAndTime>UTCDateTime>Date>Month"`
		D  int `xml:"Body>GetSystemDateAndTimeResponse>SystemDateAndTime>UTCDateTime>Date>Day"`
		H  int `xml:"Body>GetSystemDateAndTimeResponse>SystemDateAndTime>UTCDateTime>Time>Hour"`
		Mi int `xml:"Body>GetSystemDateAndTimeResponse>SystemDateAndTime>UTCDateTime>Time>Minute"`
		S  int `xml:"Body>GetSystemDateAndTimeResponse>SystemDateAndTime>UTCDateTime>Time>Second"`
	}
	if err := c.post(ctx, c.base()+defaultPath, 0, `<tds:GetSystemDateAndTime xmlns:tds="http://www.onvif.org/ver10/device/wsdl"/>`, false, &out); err != nil || out.Y == 0 {
		return 0
	}
	cam := time.Date(out.Y, time.Month(out.M), out.D, out.H, out.Mi, out.S, 0, time.UTC)
	return cam.Sub(c.Now().UTC())
}

func (c *Client) call(ctx context.Context, endpoint string, offset time.Duration, body string, out interface{}) error {
	return c.post(ctx, endpoint, offset, body, true, out)
}

func (c *Client) post(ctx context.Context, endpoint string, offset time.Duration, body string, signed bool, out interface{}) error {
	header := ""
	if signed && c.Username != "" {
		h, err := c.securityHeader(offset)
		if err != nil {
			return err
		}
		header = h
	}
	env := `<?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope"><s:Header>` + header + `</s:Header><s:Body>` + body + `</s:Body></s:Envelope>`
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewBufferString(env))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", `application/soap+xml; charset=utf-8`)
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return fmt.Errorf("onvif: camera unreachable: %w", err)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return err
	}
	if resp.StatusCode == http.StatusUnauthorized || bytes.Contains(raw, []byte("NotAuthorized")) || bytes.Contains(raw, []byte("Sender not Authorized")) {
		return ErrAuth
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("onvif: camera answered HTTP %d", resp.StatusCode)
	}
	if err := xml.Unmarshal(raw, out); err != nil {
		return fmt.Errorf("onvif: unreadable answer: %w", err)
	}
	return nil
}

// securityHeader is the WS-Security UsernameToken with a password digest, which every ONVIF device must accept.
func (c *Client) securityHeader(offset time.Duration) (string, error) {
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce); err != nil {
		return "", err
	}
	created := c.Now().UTC().Add(offset).Format("2006-01-02T15:04:05Z")
	return `<wsse:Security xmlns:wsse="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd" xmlns:wsu="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd"><wsse:UsernameToken><wsse:Username>` +
		xmlEscape(c.Username) + `</wsse:Username><wsse:Password Type="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest">` +
		PasswordDigest(nonce, created, c.Password) + `</wsse:Password><wsse:Nonce EncodingType="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary">` +
		base64.StdEncoding.EncodeToString(nonce) + `</wsse:Nonce><wsu:Created>` + created + `</wsu:Created></wsse:UsernameToken></wsse:Security>`, nil
}

// PasswordDigest is base64(sha1(nonce + created + password)) as the UsernameToken profile defines it.
func PasswordDigest(nonce []byte, created, password string) string {
	h := sha1.New()
	h.Write(nonce)
	h.Write([]byte(created))
	h.Write([]byte(password))
	return base64.StdEncoding.EncodeToString(h.Sum(nil))
}

func xmlEscape(s string) string {
	var b bytes.Buffer
	_ = xml.EscapeText(&b, []byte(s))
	return b.String()
}
