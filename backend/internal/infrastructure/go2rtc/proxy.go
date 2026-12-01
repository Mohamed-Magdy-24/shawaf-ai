package go2rtc

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"time"
)

// Proxy handles Zero-Trust SDP exchange between authorized clients and internal go2rtc sidecar
type Proxy struct {
	// h264Fallback also registers an ffmpeg H.264 converter next to the camera stream, so a camera that
	// sends H.265 (Hikvision and others) still plays in browsers that cannot decode it. go2rtc only starts
	// the converter when the viewer's browser asks for H.264 and the camera does not send it.
	h264Fallback bool
	go2rtcURL    string
	httpClient   *http.Client
}

// NewProxy initializes the go2rtc SDP proxy
func NewProxy(go2rtcURL string) *Proxy {
	if go2rtcURL == "" {
		go2rtcURL = os.Getenv("GO2RTC_INTERNAL_URL")
	}
	return &Proxy{
		h264Fallback: os.Getenv("GO2RTC_H264_FALLBACK") != "off",
		go2rtcURL:    go2rtcURL,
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
	success := false
	defer func() {
		if !success {
			p.DeleteStream(name)
		}
	}()
	target := p.go2rtcURL + "/api/streams?name=" + url.QueryEscape(name) + "&src=" + url.QueryEscape(guarded)
	if p.h264Fallback {
		// One PUT carries both sources. A second PUT would replace the camera source instead of adding to it.
		// go2rtc starts the converter only when the viewer's browser cannot play what the camera sends.
		target += "&src=" + url.QueryEscape("ffmpeg:"+guarded+"#video=h264")
	}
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
		log.Printf("[Video] relay refused session stream registration: HTTP %d", res.StatusCode)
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
	success = true
	return string(b), nil
}

func (p *Proxy) DeleteStream(name string) {
	lastProblem := "no response"
	for attempt := 0; attempt < 3; attempt++ {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		req, e := http.NewRequestWithContext(ctx, http.MethodDelete, p.go2rtcURL+"/api/streams?src="+url.QueryEscape(name), nil)
		if e != nil {
			cancel()
			break
		}
		res, e := p.httpClient.Do(req)
		ok := false
		if e == nil {
			res.Body.Close()
			ok = res.StatusCode == 200 || res.StatusCode == 204 || res.StatusCode == 404
			if !ok {
				lastProblem = fmt.Sprintf("relay answered HTTP %d", res.StatusCode)
			}
		} else {
			lastProblem = "relay unreachable or slow (" + e.Error() + ")"
		}
		cancel()
		if ok {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	log.Printf("[Video] Session producer deletion could not be confirmed (%s); relay has been closed.", lastProblem)
}
func (p *Proxy) HasConsumers(name string) bool {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	req, e := http.NewRequestWithContext(ctx, http.MethodGet, p.go2rtcURL+"/api/streams?src="+url.QueryEscape(name), nil)
	if e != nil {
		return false
	}
	res, e := p.httpClient.Do(req)
	if e != nil {
		return false
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return false
	}
	var data struct {
		Consumers []json.RawMessage `json:"consumers"`
	}
	if json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&data) != nil {
		return false
	}
	return len(data.Consumers) > 0
}
