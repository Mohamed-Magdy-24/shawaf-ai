// loadsim simulates many cameras against a running edged: heartbeats and events like the worker
// sends them, operators reading the API, and WebSocket clients receiving alerts. It measures the
// SOFTWARE side only (API, ingest, database, WebSocket). It does not run video or the AI model.
//
//	go run ./cmd/loadsim -base http://127.0.0.1:18080 -site <uuid> -cams 200 -dur 30s \
//	   -user U -pass P -edge-token T -pid <edged pid>
//
// The cameras must already exist in the site (see scripts/loadsim_seed.sh).
package main

import (
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

type stat struct {
	mu   sync.Mutex
	lat  []float64
	errs int64
	n    int64
}

func (s *stat) add(d time.Duration, ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.n++
	if !ok {
		s.errs++
		return
	}
	s.lat = append(s.lat, float64(d.Microseconds())/1000)
}

func pct(v []float64, p float64) float64 {
	if len(v) == 0 {
		return 0
	}
	sort.Float64s(v)
	return v[int(float64(len(v)-1)*p)]
}

func (s *stat) report(name string) map[string]interface{} {
	s.mu.Lock()
	defer s.mu.Unlock()
	return map[string]interface{}{"name": name, "requests": s.n, "errors": s.errs,
		"p50_ms": pct(s.lat, .5), "p95_ms": pct(s.lat, .95), "p99_ms": pct(s.lat, .99)}
}

var client = &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{MaxIdleConnsPerHost: 512, MaxConnsPerHost: 0}}

func call(method, u, token string, body interface{}) (int, []byte, time.Duration) {
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, _ := http.NewRequest(method, u, rd)
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	t0 := time.Now()
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, time.Since(t0)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, b, time.Since(t0)
}

func cpuTicks(pid int) (float64, float64) {
	b, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/stat")
	if err != nil {
		return 0, 0
	}
	f := strings.Fields(string(b[strings.LastIndex(string(b), ")")+2:]))
	ut, _ := strconv.ParseFloat(f[11], 64)
	st, _ := strconv.ParseFloat(f[12], 64)
	rss, _ := strconv.ParseFloat(f[21], 64)
	return (ut + st) / 100.0, rss * 4096 / 1e6
}

func main() {
	base := flag.String("base", "http://127.0.0.1:18080", "edged address")
	site := flag.String("site", "", "site id that already has the cameras")
	cams := flag.Int("cams", 50, "simulated cameras")
	prefix := flag.String("prefix", "sim", "camera id prefix (sim0, sim1 ...)")
	evPerMin := flag.Float64("events-per-cam-min", 6, "events each camera sends per minute")
	hb := flag.Duration("hb", 5*time.Second, "heartbeat interval per camera (worker default 5s)")
	apiClients := flag.Int("api-clients", 10, "operators polling the API")
	wsClients := flag.Int("ws", 4, "WebSocket clients")
	dur := flag.Duration("dur", 30*time.Second, "test length")
	pid := flag.Int("pid", 0, "edged process id, to report its CPU and memory")
	flag.Parse()
	user, pass, edge := os.Getenv("LOADSIM_USER"), os.Getenv("LOADSIM_PASS"), os.Getenv("LOADSIM_EDGE_TOKEN")
	if *site == "" || user == "" || edge == "" {
		fmt.Fprintln(os.Stderr, "need -site, LOADSIM_USER, LOADSIM_PASS, LOADSIM_EDGE_TOKEN")
		os.Exit(2)
	}
	code, b, _ := call("POST", *base+"/api/v1/auth/login", "", map[string]string{"username": user, "password": pass})
	var lg struct {
		Token string `json:"token"`
	}
	json.Unmarshal(b, &lg)
	if code != 200 || lg.Token == "" {
		fmt.Fprintln(os.Stderr, "login failed", code)
		os.Exit(1)
	}
	tok := lg.Token
	stats := map[string]*stat{"heartbeat": {}, "event_ingest": {}, "api_cameras": {}, "api_violations": {}, "api_analytics": {}}
	var wsGot, wsOK, wsRejected, sent int64
	stop := make(chan struct{})
	var wg sync.WaitGroup
	cpu0, _ := cpuTicks(*pid)
	t0 := time.Now()

	for i := 0; i < *wsClients; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c, tb, _ := call("POST", *base+"/api/v1/ws-ticket", tok, map[string]string{"site_id": *site})
			var tk struct {
				Ticket string `json:"ticket"`
			}
			json.Unmarshal(tb, &tk)
			if c != 200 || tk.Ticket == "" {
				atomic.AddInt64(&wsRejected, 1)
				return
			}
			u, _ := url.Parse(*base)
			u.Scheme = "ws"
			u.Path = "/api/v1/ws"
			u.RawQuery = "ticket=" + tk.Ticket
			conn, _, err := websocket.DefaultDialer.Dial(u.String(), nil)
			if err != nil {
				atomic.AddInt64(&wsRejected, 1)
				return
			}
			atomic.AddInt64(&wsOK, 1)
			defer conn.Close()
			go func() { <-stop; conn.Close() }()
			for {
				if _, msg, err := conn.ReadMessage(); err != nil {
					return
				} else if bytes.Contains(msg, []byte("sim")) {
					atomic.AddInt64(&wsGot, 1)
				}
			}
		}()
	}
	time.Sleep(500 * time.Millisecond)
	for i := 0; i < *cams; i++ {
		id := fmt.Sprintf("%s%d", *prefix, i)
		wg.Add(2)
		go func() { // heartbeat loop
			defer wg.Done()
			time.Sleep(time.Duration(i) * (*hb) / time.Duration(*cams))
			tk := time.NewTicker(*hb)
			defer tk.Stop()
			for {
				t := time.Now()
				c, _, _ := call("POST", *base+"/api/v1/edge/heartbeat", edge, map[string]interface{}{"site_id": *site, "camera_id": id, "fps": 5, "drops": 0, "latency_ms": 60})
				stats["heartbeat"].add(time.Since(t), c == 200 || c == 204)
				select {
				case <-stop:
					return
				case <-tk.C:
				}
			}
		}()
		go func() { // event loop
			defer wg.Done()
			if *evPerMin <= 0 {
				return
			}
			gap := time.Duration(float64(time.Minute) / *evPerMin)
			time.Sleep(time.Duration(i) * gap / time.Duration(*cams))
			tk := time.NewTicker(gap)
			defer tk.Stop()
			n := 0
			for {
				n++
				ev := map[string]interface{}{"event_id": fmt.Sprintf("%s-%d-%d", id, t0.UnixNano(), n), "site_id": *site, "camera_id": id,
					"event_type": "INTRUSION", "severity": "WARNING", "occurred_at": time.Now().UTC().Format(time.RFC3339Nano),
					"confidence": 0.8, "model_id": "sim", "model_version": "1", "rule_id": "r", "rule_version": "1", "snapshot_rel_path": "sim/x.jpg"}
				t := time.Now()
				c, _, _ := call("POST", *base+"/api/v1/edge/events", edge, ev)
				atomic.AddInt64(&sent, 1)
				stats["event_ingest"].add(time.Since(t), c == 201 || c == 200)
				select {
				case <-stop:
					return
				case <-tk.C:
				}
			}
		}()
	}
	paths := []struct{ name, p string }{
		{"api_cameras", "/api/v1/sites/" + *site + "/cameras"},
		{"api_violations", "/api/v1/violations?site_id=" + *site},
		{"api_analytics", "/api/v1/analytics/dashboard?site_id=" + *site},
	}
	for i := 0; i < *apiClients; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			k := i
			for {
				p := paths[k%len(paths)]
				k++
				t := time.Now()
				c, _, _ := call("GET", *base+p.p, tok, nil)
				stats[p.name].add(time.Since(t), c == 200)
				select {
				case <-stop:
					return
				case <-time.After(1 * time.Second):
				}
			}
		}()
	}
	time.Sleep(*dur)
	close(stop)
	el := time.Since(t0).Seconds()
	wg.Wait()
	cpu1, rss := cpuTicks(*pid)
	out := map[string]interface{}{"cameras": *cams, "seconds": el, "events_sent": sent,
		"ws_connected": wsOK, "ws_rejected": wsRejected, "ws_alert_messages_received": wsGot,
		"edged_cpu_percent_of_one_core": (cpu1 - cpu0) / el * 100, "edged_rss_mb": rss}
	var rows []interface{}
	for _, n := range []string{"heartbeat", "event_ingest", "api_cameras", "api_violations", "api_analytics"} {
		rows = append(rows, stats[n].report(n))
	}
	out["endpoints"] = rows
	j, _ := json.MarshalIndent(out, "", " ")
	fmt.Println(string(j))
}
