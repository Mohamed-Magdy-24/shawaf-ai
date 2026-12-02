package ws

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
	"github.com/industrial-ai/surveillance/backend/internal/domain"
)

var upgrader = websocket.Upgrader{
	ReadBufferSize:  1024,
	WriteBufferSize: 1024,
	CheckOrigin: func(r *http.Request) bool {
		// Browsers always send Origin; refuse a page from any origin the admin has not allowed.
		// Requests without Origin come from non-browser clients, which hold no ambient cookies.
		o := r.Header.Get("Origin")
		return o == "" || OriginAllowed == nil || OriginAllowed(o)
	},
}

// OriginAllowed is set by the HTTP layer to the same origin policy CORS uses.
var OriginAllowed func(origin string) bool

// Client represents a connected WebSocket operator
type Client struct {
	hub      *Hub
	conn     *websocket.Conn
	send     chan []byte
	siteID   string
	userID   string
	joinedAt time.Time
	check    func() bool
	expires  time.Time
	// Owned by the hub loop. A client whose buffer is full misses messages instead of being
	// dropped at once; it is told to resync, and only evicted if it stays stalled.
	dropped  int
	lagSince time.Time
}

// Ticket holds single-use temporary authorization for WebSocket connection
type Ticket struct {
	SiteID         string
	UserID         string
	ExpiresAt      time.Time
	Check          func() bool
	SessionExpires time.Time
}

// Hub manages active WebSocket connections with tenant isolation and single-use tickets
type Hub struct {
	mu           sync.RWMutex
	clients      map[*Client]bool
	pending      map[string]int // reserved by HandleWS, not yet registered by the run loop
	pendingTotal int
	siteClients  map[string]map[*Client]bool
	tickets      map[string]*Ticket
	ticketMu     sync.Mutex
	broadcastCh  chan *BroadcastMessage
	registerCh   chan *Client
	unregisterCh chan *Client
	dropped      atomic.Int64 // live alerts not pushed because the fan-out queue was full
}

type BroadcastMessage struct {
	SiteID  string
	Payload []byte
}

// NewHub initializes a new WebSocket Hub
func NewHub() *Hub {
	return &Hub{
		clients:      make(map[*Client]bool),
		pending:      make(map[string]int),
		siteClients:  make(map[string]map[*Client]bool),
		tickets:      make(map[string]*Ticket),
		broadcastCh:  make(chan *BroadcastMessage, 256),
		registerCh:   make(chan *Client),
		unregisterCh: make(chan *Client),
	}
}

// CreateTicket issues a 30-second single-use ticket for a validated user session
func (h *Hub) CreateTicket(siteID, userID string) string {
	return h.CreateCheckedTicket(siteID, userID, nil, time.Now().Add(30*time.Second))
}
func (h *Hub) CreateCheckedTicket(siteID, userID string, check func() bool, expires time.Time) string {
	h.ticketMu.Lock()
	defer h.ticketMu.Unlock()

	ticketID := uuid.New().String()
	h.tickets[ticketID] = &Ticket{
		SiteID:    siteID,
		UserID:    userID,
		ExpiresAt: time.Now().Add(30 * time.Second),
		Check:     check, SessionExpires: expires,
	}
	return ticketID
}

// ConsumeTicket validates and immediately burns the single-use ticket
func (h *Hub) ConsumeTicket(ticketID string) (*Ticket, bool) {
	h.ticketMu.Lock()
	defer h.ticketMu.Unlock()

	ticket, exists := h.tickets[ticketID]
	if !exists {
		return nil, false
	}
	delete(h.tickets, ticketID) // Burn immediately

	if time.Now().After(ticket.ExpiresAt) {
		return nil, false
	}
	return ticket, true
}

// Run starts the WebSocket hub event loop
func (h *Hub) Run() {
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case client := <-h.registerCh:
			h.release(client.userID)
			// Recheck after the consume/upgrade queue window, before any broadcast.
			if time.Now().After(client.expires) || (client.check != nil && !client.check()) {
				client.conn.Close()
				close(client.send)
				continue
			}
			h.mu.Lock()
			h.clients[client] = true
			if _, exists := h.siteClients[client.siteID]; !exists {
				h.siteClients[client.siteID] = make(map[*Client]bool)
			}
			h.siteClients[client.siteID][client] = true
			h.mu.Unlock()
			log.Printf("[WSHub] Client registered: site=%s user=%s", client.siteID, client.userID)

		case client := <-h.unregisterCh:
			h.mu.Lock()
			if _, exists := h.clients[client]; exists {
				delete(h.clients, client)
				close(client.send)
				if siteMap, ok := h.siteClients[client.siteID]; ok {
					delete(siteMap, client)
					if len(siteMap) == 0 {
						delete(h.siteClients, client.siteID)
					}
				}
			}
			h.mu.Unlock()
			log.Printf("[WSHub] Client disconnected: site=%s user=%s", client.siteID, client.userID)

		case msg := <-h.broadcastCh:
			h.mu.Lock()
			targets := h.siteClients[msg.SiteID]
			now := time.Now()
			for client := range targets {
				if client.dropped > 0 {
					// Tell the client it missed events so it reloads, once there is room again.
					select {
					case client.send <- resyncNotice:
						client.dropped = 0
						client.lagSince = time.Time{}
					default:
					}
				}
				select {
				case client.send <- msg.Payload:
				default:
					client.dropped++
					if client.lagSince.IsZero() {
						client.lagSince = now
					} else if now.Sub(client.lagSince) > MaxClientLag {
						close(client.send)
						delete(h.clients, client)
						delete(targets, client)
					}
				}
			}
			h.mu.Unlock()

		case <-ticker.C:
			// Cleanup expired tickets
			h.ticketMu.Lock()
			now := time.Now()
			for id, t := range h.tickets {
				if now.After(t.ExpiresAt) {
					delete(h.tickets, id)
				}
			}
			h.ticketMu.Unlock()
		}
	}
}

// Connection caps. One operator rarely needs more than a few tabs; the total protects memory
// (each socket holds buffers). Both are refused with 503 before the upgrade.
// MaxClientLag is how long a client may keep a full send buffer before it is disconnected.
var MaxClientLag = 10 * time.Second

// resyncNotice tells a client that it missed events and should reload what it shows.
var resyncNotice = []byte(`{"type":"resync"}`)

const (
	MaxConnectionsPerUser = 20
	MaxConnectionsTotal   = 1000
)

func (h *Hub) countLocked(userID string) (user, total int) {
	for c := range h.clients {
		if c.userID == userID {
			user++
		}
	}
	return user + h.pending[userID], len(h.clients) + h.pendingTotal
}

func (h *Hub) atCapacity(userID string) bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	u, t := h.countLocked(userID)
	return t >= MaxConnectionsTotal || u >= MaxConnectionsPerUser
}

// reserve counts a connection that is about to register, so a burst of simultaneous upgrades
// cannot all pass the cap check before any of them is visible.
func (h *Hub) reserve(userID string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	u, t := h.countLocked(userID)
	if t >= MaxConnectionsTotal || u >= MaxConnectionsPerUser {
		return false
	}
	h.pending[userID]++
	h.pendingTotal++
	return true
}

func (h *Hub) release(userID string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.pending[userID] > 0 {
		h.pending[userID]--
		h.pendingTotal--
	}
}

// Broadcast sends a message to all connected clients authorized for a specific site
func (h *Hub) Broadcast(siteID string, payload []byte) {
	h.broadcastCh <- &BroadcastMessage{
		SiteID:  siteID,
		Payload: payload,
	}
}

// HandleWS upgrades an incoming HTTP request to a WebSocket connection after validating ticket
// HandleWS serves the site-less route. The route has no site in its path, so a client that names a site
// with the site_id query parameter gets the same check as HandleSiteWS. Events are always scoped to the
// ticket's site.
func (h *Hub) HandleWS(w http.ResponseWriter, r *http.Request) {
	h.serveWS(w, r, r.URL.Query().Get("site_id"))
}

// HandleSiteWS is HandleWS for a URL that names a site: a ticket minted for another site is refused,
// so the site in the path is never ignored.
func (h *Hub) HandleSiteWS(w http.ResponseWriter, r *http.Request, siteID string) {
	h.serveWS(w, r, siteID)
}

func (h *Hub) serveWS(w http.ResponseWriter, r *http.Request, requestedSiteID string) {
	ticketID := r.URL.Query().Get("ticket")
	if ticketID == "" {
		http.Error(w, `{"error":"ticket parameter required"}`, http.StatusUnauthorized)
		return
	}

	ticket, valid := h.ConsumeTicket(ticketID)
	if !valid || time.Now().After(ticket.SessionExpires) || (ticket.Check != nil && !ticket.Check()) {
		http.Error(w, `{"error":"invalid or expired ticket"}`, http.StatusForbidden)
		return
	}
	if requestedSiteID != "" && ticket.SiteID != requestedSiteID {
		http.Error(w, `{"error":"ticket is for a different site"}`, http.StatusForbidden)
		return
	}

	if !h.reserve(ticket.UserID) {
		w.Header().Set("Retry-After", "5")
		http.Error(w, `{"error":"too many live connections; close another tab and retry"}`, http.StatusServiceUnavailable)
		return
	}

	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		h.release(ticket.UserID)
		log.Printf("[WSHub] Upgrade failed: %v", err)
		return
	}

	client := &Client{
		hub:      h,
		conn:     conn,
		send:     make(chan []byte, 128),
		siteID:   ticket.SiteID,
		userID:   ticket.UserID,
		joinedAt: time.Now(),
		check:    ticket.Check, expires: ticket.SessionExpires,
	}

	h.registerCh <- client
	if client.check != nil && !client.check() {
		conn.Close()
	}
	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for range ticker.C {
			if time.Now().After(client.expires) || (client.check != nil && !client.check()) {
				conn.Close()
				return
			}
			h.mu.RLock()
			_, alive := h.clients[client]
			h.mu.RUnlock()
			if !alive {
				return
			}
		}
	}()

	// Start read/write pumps
	go client.writePump()
	go client.readPump()
}

func (c *Client) readPump() {
	defer func() {
		c.hub.unregisterCh <- c
		c.conn.Close()
	}()

	c.conn.SetReadLimit(4096)
	_ = c.conn.SetReadDeadline(time.Now().Add(60 * time.Second))
	c.conn.SetPongHandler(func(string) error {
		_ = c.conn.SetReadDeadline(time.Now().Add(60 * time.Second))
		return nil
	})

	for {
		_, _, err := c.conn.ReadMessage()
		if err != nil {
			break
		}
	}
}

func (c *Client) writePump() {
	ticker := time.NewTicker(25 * time.Second)
	defer func() {
		ticker.Stop()
		c.conn.Close()
	}()

	for {
		select {
		case msg, ok := <-c.send:
			_ = c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if !ok {
				_ = c.conn.WriteMessage(websocket.CloseMessage, []byte{})
				return
			}

			// One JSON document per frame. Batching several documents into one frame, separated by
			// newlines, made the client's JSON parse fail and lose every event in a burst.
			if err := c.conn.WriteMessage(websocket.TextMessage, msg); err != nil {
				return
			}
			for n := len(c.send); n > 0; n-- {
				next, ok := <-c.send
				if !ok {
					return
				}
				if err := c.conn.WriteMessage(websocket.TextMessage, next); err != nil {
					return
				}
			}

		case <-ticker.C:
			_ = c.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := c.conn.WriteMessage(websocket.PingMessage, nil); err != nil {
				return
			}
		}
	}
}

// BroadcastEvent formats and broadcasts an event to the hub
func (h *Hub) BroadcastEvent(siteID string, event interface{}) error {
	bytes, err := json.Marshal(map[string]interface{}{
		"type":    "alert.new",
		"site_id": siteID,
		"data":    event,
	})
	if err != nil {
		return err
	}
	// Live push is best effort: the alert is already stored, and the app reads the inbox. A full
	// queue must never stall the ingest request that is waiting on this call.
	select {
	case h.broadcastCh <- &BroadcastMessage{SiteID: siteID, Payload: bytes}:
	default:
		h.dropped.Add(1)
	}
	return nil
}

// DroppedBroadcasts is how many live alerts were skipped because the fan-out queue was full.
func (h *Hub) DroppedBroadcasts() int64 { return h.dropped.Load() }

// Name implements outbox.NotificationChannel
func (h *Hub) Name() string {
	return "WEBSOCKET"
}

// Send implements outbox.NotificationChannel
func (h *Hub) Send(ctx context.Context, item *domain.OutboxItem) error {
	h.Broadcast(item.SiteID, []byte(item.PayloadJSON))
	return nil
}

// DisconnectUser closes live sessions and burns unused tickets after an account change.
func (h *Hub) DisconnectUser(userID string) {
	h.mu.Lock()
	for c := range h.clients {
		if c.userID == userID {
			c.conn.Close()
		}
	}
	h.mu.Unlock()
	h.ticketMu.Lock()
	for id, t := range h.tickets {
		if t.UserID == userID {
			delete(h.tickets, id)
		}
	}
	h.ticketMu.Unlock()
}
