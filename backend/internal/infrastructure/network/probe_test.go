package network

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"net"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/bluenviron/gortsplib/v4"
	"github.com/bluenviron/gortsplib/v4/pkg/auth"
	"github.com/bluenviron/gortsplib/v4/pkg/base"
	"github.com/bluenviron/gortsplib/v4/pkg/description"
	"github.com/bluenviron/gortsplib/v4/pkg/format"
	"github.com/bluenviron/gortsplib/v4/pkg/liberrors"
	"github.com/pion/rtp"
)

// Real in-process RTSP server plus real ffmpeg publisher/decoder, not a mocked probe.
type probeServer struct {
	server     *gortsplib.Server
	mu         sync.Mutex
	stream     *gortsplib.ServerStream
	user, pass string
}

func (h *probeServer) OnAnnounce(c *gortsplib.ServerHandlerOnAnnounceCtx) (*base.Response, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.stream = &gortsplib.ServerStream{Server: h.server, Desc: c.Description}
	err := h.stream.Initialize()
	return &base.Response{StatusCode: 200}, err
}
func (h *probeServer) OnDescribe(c *gortsplib.ServerHandlerOnDescribeCtx) (*base.Response, *gortsplib.ServerStream, error) {
	if !c.Conn.VerifyCredentials(c.Request, h.user, h.pass) {
		return &base.Response{StatusCode: 401}, nil, liberrors.ErrServerAuth{}
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if strings.Trim(c.Path, "/") == "missing" || h.stream == nil {
		return &base.Response{StatusCode: 404}, nil, nil
	}
	return &base.Response{StatusCode: 200}, h.stream, nil
}
func (h *probeServer) OnSetup(c *gortsplib.ServerHandlerOnSetupCtx) (*base.Response, *gortsplib.ServerStream, error) {
	if c.Session.State() == gortsplib.ServerSessionStatePreRecord {
		return &base.Response{StatusCode: 200}, nil, nil
	}
	if !c.Conn.VerifyCredentials(c.Request, h.user, h.pass) {
		return &base.Response{StatusCode: 401}, nil, liberrors.ErrServerAuth{}
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	return &base.Response{StatusCode: 200}, h.stream, nil
}
func (h *probeServer) OnPlay(c *gortsplib.ServerHandlerOnPlayCtx) (*base.Response, error) {
	return &base.Response{StatusCode: 200}, nil
}
func (h *probeServer) OnRecord(c *gortsplib.ServerHandlerOnRecordCtx) (*base.Response, error) {
	c.Session.OnPacketRTPAny(func(m *description.Media, f format.Format, p *rtp.Packet) {
		h.mu.Lock()
		defer h.mu.Unlock()
		h.stream.WritePacketRTP(m, p)
	})
	return &base.Response{StatusCode: 200}, nil
}
func TestRealRTSPDigestSDPFrame(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Fatal("ffmpeg required for real probe integration test")
	}
	secret := make([]byte, 24)
	rand.Read(secret)
	h := &probeServer{user: hex.EncodeToString(secret[:8]), pass: hex.EncodeToString(secret[8:])}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := l.Addr().String()
	l.Close()
	h.server = &gortsplib.Server{Handler: h, RTSPAddress: addr, AuthMethods: []auth.VerifyMethod{auth.VerifyMethodDigestMD5}}
	if err = h.server.Start(); err != nil {
		t.Fatal(err)
	}
	defer h.server.Close()
	publisher := exec.Command("ffmpeg", "-hide_banner", "-loglevel", "error", "-re", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=5", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-g", "5", "-f", "rtsp", "-rtsp_transport", "tcp", "rtsp://"+addr+"/live")
	if err = publisher.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { publisher.Process.Kill(); publisher.Wait() }()
	deadline := time.Now().Add(5 * time.Second)
	for {
		h.mu.Lock()
		ready := h.stream != nil
		h.mu.Unlock()
		if ready {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("real publisher failed to start")
		}
		time.Sleep(25 * time.Millisecond)
	}
	target := "rtsp://" + h.user + ":" + h.pass + "@" + addr
	result := TestRTSPConnection(context.Background(), target+"/live", 10*time.Second)
	if !result.Reachable || !result.Data.Stages.FrameDecoded || result.Data.StreamInfo.Width != 320 || result.Data.StreamInfo.Height != 240 {
		t.Fatalf("real frame failed: stage=%v code=%v", result.Data.FailedStage, result.Data.ErrorCode)
	}
	if result.Data.ProbeLatencyMs <= 0 || len(result.Data.StageLatencyMs) != 5 {
		t.Fatal("real measured timing missing")
	}
	t.Logf("REAL DIGEST+SDP+FRAME PASS: %dx%d codec=%s elapsed=%.2fms", result.Data.StreamInfo.Width, result.Data.StreamInfo.Height, result.Data.StreamInfo.Codec, result.LatencyMs)
	for _, p := range []struct{ path, pass, failed string }{{"/missing", h.pass, "stream_described"}, {"/live", h.pass + "invalid", "rtsp_auth_ok"}} {
		r := TestRTSPConnection(context.Background(), "rtsp://"+h.user+":"+p.pass+"@"+addr+p.path, 3*time.Second)
		if r.Reachable || r.Data.FailedStage == nil || *r.Data.FailedStage != p.failed || r.Data.Stages.FrameDecoded {
			t.Fatalf("negative result wrongly passed: expected %s; result=%+v data=%+v", p.failed, r, r.Data)
		}
	}
	publisher.Process.Kill()
	publisher.Wait()
	r := TestRTSPConnection(context.Background(), target+"/live", 2*time.Second)
	if r.Reachable || r.Data.Stages.FrameDecoded {
		t.Fatal("no-frame stream must not pass")
	}
}
func TestProbeRejectsMetadata(t *testing.T) {
	r := TestRTSPConnection(context.Background(), "rtsp://169.254.169.254/live", time.Second)
	if r.Reachable || r.Data.ErrorCode == nil || *r.Data.ErrorCode != "SSRF_BLOCKED" {
		t.Fatal("metadata allowed")
	}
}
