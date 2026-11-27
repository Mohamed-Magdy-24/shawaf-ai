package ports

import (
	"context"
	"time"
)

// GateLine is a counting line across a camera picture, in 0..1 coordinates. Walking from the left of the
// line (looking from point 1 to point 2) to its right counts as "in".
type GateLine struct {
	X1, Y1, X2, Y2 float64
}

// GateBucket is the crossings of one camera in one 5-minute bucket.
type GateBucket struct {
	CameraID string
	Start    time.Time
	In, Out  int
}

// GateStore keeps gate lines and crossing counts inside the tenant scope. Counts only, never people.
type GateStore interface {
	// GateLine returns ErrNotFound when the camera has no line.
	GateLine(ctx context.Context, siteID, cameraID string) (GateLine, error)
	// SetGateLine returns ErrNotFound when the camera is not in the site.
	SetGateLine(ctx context.Context, siteID, cameraID string, l GateLine) error
	DeleteGateLine(ctx context.Context, siteID, cameraID string) error
	// RecordGate adds crossings to a bucket. ErrNotFound when the camera is not in the site.
	RecordGate(ctx context.Context, siteID, cameraID string, bucket time.Time, in, out int) error
	// GateBuckets lists the buckets in [from, to) and the site's timezone name.
	GateBuckets(ctx context.Context, siteID string, from, to time.Time) ([]GateBucket, string, error)
}

type batchKey struct{}

// WithBatchID tags a context with the upload's batch id so the store can skip a repeat.
func WithBatchID(ctx context.Context, id string) context.Context {
	if id == "" {
		return ctx
	}
	return context.WithValue(ctx, batchKey{}, id)
}

// BatchIDFrom returns the batch id set by WithBatchID, or "".
func BatchIDFrom(ctx context.Context) string {
	v, _ := ctx.Value(batchKey{}).(string)
	return v
}
