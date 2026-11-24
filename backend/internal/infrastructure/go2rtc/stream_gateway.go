package go2rtc

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"time"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

type StreamGateway struct {
	baseURL    string
	httpClient *http.Client
}

func NewStreamGateway(baseURL string) *StreamGateway {
	return &StreamGateway{
		baseURL: baseURL,
		httpClient: &http.Client{
			Timeout:       4 * time.Second,
			CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse },
		},
	}
}

// RegisterLiveStream is retained for interface compatibility. Inventory no longer
// creates producers; authenticated SDP sessions own their producers.
func (g *StreamGateway) RegisterLiveStream(ctx context.Context, streamName, rtspURL string) error {
	return nil
}

// DeregisterLiveStream removes a stream from go2rtc
func (g *StreamGateway) DeregisterLiveStream(ctx context.Context, streamName string) error {
	endpoint := fmt.Sprintf("%s/api/streams?name=%s", g.baseURL, url.QueryEscape(streamName))
	req, err := http.NewRequestWithContext(ctx, http.MethodDelete, endpoint, nil)
	if err != nil {
		return err
	}

	resp, err := g.httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	return nil
}

// Ensure StreamGateway implements ports.StreamGatewayPort
var _ ports.StreamGatewayPort = (*StreamGateway)(nil)
