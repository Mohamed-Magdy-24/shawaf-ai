package ws

import (
	"github.com/gorilla/websocket"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestTicketAndRetainedConnectionRevalidation(t *testing.T) {
	h := NewHub()
	go h.Run()
	var valid atomic.Bool
	valid.Store(true)
	srv := httptest.NewServer(http.HandlerFunc(h.HandleWS))
	defer srv.Close()
	open := func(ticket string) (*websocket.Conn, error) {
		c, _, e := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+"?ticket="+ticket, nil)
		return c, e
	}
	ticket := h.CreateCheckedTicket("site", "user", valid.Load, time.Now().Add(time.Minute))
	c, e := open(ticket)
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	pending := h.CreateCheckedTicket("site", "user", valid.Load, time.Now().Add(time.Minute))
	valid.Store(false)
	h.DisconnectUser("user")
	c.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, _, e = c.ReadMessage(); e == nil {
		t.Fatal("revoked socket retained")
	}
	if _, e = open(pending); e == nil {
		t.Fatal("pending ticket survived logout")
	}
	// A consumed ticket must be checked again before upgrade, independently of its mint state.
	valid.Store(true)
	ticket = h.CreateCheckedTicket("site", "race", valid.Load, time.Now().Add(time.Minute))
	valid.Store(false)
	if _, e = open(ticket); e == nil {
		t.Fatal("upgrade accepted revoked ticket")
	}
	valid.Store(true)
	ticket = h.CreateCheckedTicket("site", "expiry", valid.Load, time.Now().Add(100*time.Millisecond))
	c, e = open(ticket)
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	c.SetReadDeadline(time.Now().Add(3 * time.Second))
	if _, _, e = c.ReadMessage(); e == nil {
		t.Fatal("expired socket retained")
	}
}

func TestSiteWSRefusesTicketFromAnotherSite(t *testing.T) {
	h := NewHub()
	go h.Run()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.HandleSiteWS(w, r, "site-a")
	}))
	defer srv.Close()
	open := func(ticket string) (*websocket.Conn, error) {
		c, _, e := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http")+"?ticket="+ticket, nil)
		return c, e
	}
	if c, e := open(h.CreateTicket("site-b", "user")); e == nil {
		c.Close()
		t.Fatal("a ticket for site-b opened a socket on the site-a path")
	}
	c, e := open(h.CreateTicket("site-a", "user"))
	if e != nil {
		t.Fatalf("matching site refused: %v", e)
	}
	c.Close()
}

func TestWSRouteRefusesTicketForNamedOtherSite(t *testing.T) {
	h := NewHub()
	go h.Run()
	srv := httptest.NewServer(http.HandlerFunc(h.HandleWS))
	defer srv.Close()
	open := func(ticket, site string) (*websocket.Conn, error) {
		url := "ws" + strings.TrimPrefix(srv.URL, "http") + "?ticket=" + ticket
		if site != "" {
			url += "&site_id=" + site
		}
		c, _, e := websocket.DefaultDialer.Dial(url, nil)
		return c, e
	}
	if c, e := open(h.CreateTicket("site-b", "user"), "site-a"); e == nil {
		c.Close()
		t.Fatal("a ticket for site-b opened a socket when the client named site-a")
	}
	c, e := open(h.CreateTicket("site-a", "user"), "site-a")
	if e != nil {
		t.Fatalf("matching named site refused: %v", e)
	}
	c.Close()
	c, e = open(h.CreateTicket("site-b", "user"), "")
	if e != nil {
		t.Fatalf("site-less request with a valid ticket refused: %v", e)
	}
	c.Close()
}
