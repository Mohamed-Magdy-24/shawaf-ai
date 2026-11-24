package go2rtc

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"time"
)

// Proxy handles Zero-Trust SDP exchange between authorized clients and internal go2rtc sidecar
type Proxy struct {
	go2rtcURL  string
	httpClient *http.Client
}

// NewProxy initializes the go2rtc SDP proxy
func NewProxy(go2rtcURL string) *Proxy {
	if go2rtcURL == "" {
		go2rtcURL = os.Getenv("GO2RTC_INTERNAL_URL")
	}
	return &Proxy{
		go2rtcURL: go2rtcURL,
		httpClient: &http.Client{
			Timeout:       10 * time.Second,
			CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
}

// ExchangeSDP proxies the client's WebRTC SDP offer to go2rtc and returns the SDP answer
func (p *Proxy) ExchangeSDP(ctx context.Context, siteID, cameraID, clientSDP string) (string, error) {
	return p.ExchangeSDPStream(ctx, siteID, cameraID, "main", clientSDP)
}

// ExchangeSDPStream proxies the client's WebRTC SDP offer with stream profile selection (sub vs main)
func (p *Proxy) ExchangeSDPStream(ctx context.Context, siteID, cameraID, streamProfile, clientSDP string) (string, error) {
	if clientSDP == "" {
		return "", fmt.Errorf("SDP offer cannot be empty")
	}

	// Never fall back to a global camera ID: IDs may repeat between sites.
	candidates := []string{fmt.Sprintf("site_%s_cam_%s", siteID, cameraID)}

	var lastErr error
	for _, streamName := range candidates {
		targetURL := fmt.Sprintf("%s/api/webrtc?src=%s", p.go2rtcURL, url.QueryEscape(streamName))
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, targetURL, bytes.NewBufferString(clientSDP))
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("Content-Type", "application/sdp")

		resp, err := p.httpClient.Do(req)
		if err != nil {
			lastErr = fmt.Errorf("go2rtc unreachable at %s: %w", targetURL, err)
			continue
		}

		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		resp.Body.Close()
		if readErr != nil {
			lastErr = readErr
			continue
		}

		if resp.StatusCode == http.StatusOK || resp.StatusCode == http.StatusCreated {
			return string(body), nil
		}

		lastErr = fmt.Errorf("go2rtc returned status %d", resp.StatusCode)
	}

	if lastErr != nil {
		return "", lastErr
	}
	return "", fmt.Errorf("no stream candidate succeeded for camera %s", cameraID)
}

// ExchangeGuardedSDP creates a separate, revocable producer for one auth session.
func (p *Proxy) ExchangeGuardedSDP(ctx context.Context, name, guarded, offer string) (string, error) {
	target := p.go2rtcURL + "/api/streams?name=" + url.QueryEscape(name) + "&src=" + url.QueryEscape(guarded)
	req, e := http.NewRequestWithContext(ctx, http.MethodPut, target, nil)
	if e != nil {
		return "", e
	}
	res, e := p.httpClient.Do(req)
	if e != nil {
		return "", e
	}
	res.Body.Close()
	if res.StatusCode != 200 && res.StatusCode != 201 {
		return "", fmt.Errorf("live stream registration unavailable")
	}
	req, e = http.NewRequestWithContext(ctx, http.MethodPost, p.go2rtcURL+"/api/webrtc?src="+url.QueryEscape(name), bytes.NewBufferString(offer))
	if e != nil {
		return "", e
	}
	req.Header.Set("Content-Type", "application/sdp")
	res, e = p.httpClient.Do(req)
	if e != nil {
		return "", e
	}
	defer res.Body.Close()
	b, e := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if e != nil {
		return "", e
	}
	if res.StatusCode != 200 && res.StatusCode != 201 {
		return "", fmt.Errorf("live exchange unavailable")
	}
	return string(b), nil
}
