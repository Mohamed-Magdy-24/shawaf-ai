package ports

import (
	"context"
	"time"
)

// CameraHeartbeatUptime is how much of the time a camera was sending heartbeats, in 5-minute steps.
type CameraHeartbeatUptime struct {
	CameraID string
	// FirstBeat is the first heartbeat on record. Time before it is not counted as down.
	FirstBeat time.Time
	// Present is the number of 5-minute steps with a heartbeat inside the window.
	Present int
	// Expected is the number of 5-minute steps from max(window start, FirstBeat) to now.
	Expected int
}

// UptimeBucket is the length of one uptime step.
const UptimeBucket = 5 * time.Minute

type HeartbeatUptimeStore interface {
	CameraHeartbeatUptime(ctx context.Context, siteID string, from, to time.Time) ([]CameraHeartbeatUptime, error)
}
