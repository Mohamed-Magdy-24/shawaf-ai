package ws

import "testing"

func TestAtCapacityPerUserAndTotal(t *testing.T) {
	h := &Hub{clients: map[*Client]bool{}, pending: map[string]int{}}
	for i := 0; i < MaxConnectionsPerUser; i++ {
		h.clients[&Client{userID: "u1"}] = true
	}
	if !h.atCapacity("u1") {
		t.Fatal("u1 should be at its per-user cap")
	}
	if h.atCapacity("u2") {
		t.Fatal("another user must not be blocked by u1")
	}
	for i := 0; len(h.clients) < MaxConnectionsTotal; i++ {
		h.clients[&Client{userID: "bulk"}] = true
	}
	if !h.atCapacity("u2") {
		t.Fatal("total cap should refuse everyone")
	}
}

func TestReserveCountsPendingConnections(t *testing.T) {
	h := &Hub{clients: map[*Client]bool{}, pending: map[string]int{}}
	ok := 0
	for i := 0; i < 50; i++ {
		if h.reserve("u1") {
			ok++
		}
	}
	if ok != MaxConnectionsPerUser {
		t.Fatalf("reserved %d, want %d", ok, MaxConnectionsPerUser)
	}
	h.release("u1")
	if !h.reserve("u1") {
		t.Fatal("a released slot must be reusable")
	}
}
