package go2rtc

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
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
			Timeout: 10 * time.Second,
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

	var candidates []string
	if streamProfile == "sub" {
		candidates = []string{
			fmt.Sprintf("%s_sub", cameraID),
			cameraID,
			fmt.Sprintf("site_%s_cam_%s_sub", siteID, cameraID),
			fmt.Sprintf("site_%s_cam_%s", siteID, cameraID),
		}
	} else {
		candidates = []string{
			cameraID,
			fmt.Sprintf("%s_sub", cameraID),
			fmt.Sprintf("site_%s_cam_%s", siteID, cameraID),
			fmt.Sprintf("site_%s_cam_%s_sub", siteID, cameraID),
		}
	}

	var lastErr error
	for _, streamName := range candidates {
		targetURL := fmt.Sprintf("%s/api/webrtc?src=%s", p.go2rtcURL, streamName)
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

		body, readErr := io.ReadAll(resp.Body)
		resp.Body.Close()
		if readErr != nil {
			lastErr = readErr
			continue
		}

		if resp.StatusCode == http.StatusOK || resp.StatusCode == http.StatusCreated {
			return string(body), nil
		}

		lastErr = fmt.Errorf("go2rtc returned status %d: %s", resp.StatusCode, string(body))
	}

	if lastErr != nil {
		return "", lastErr
	}
	return "", fmt.Errorf("no stream candidate succeeded for camera %s", cameraID)
}
