package ports

import "context"

// AreaKeepClear is the purpose of a walkway or exit that must stay free.
const AreaKeepClear = "keep_clear"

// Point is one corner of a drawn area, in 0..1 picture coordinates.
type Point struct{ X, Y float64 }

type AreaStore interface {
	// Area returns the polygon of a camera, or ErrNotFound when none is drawn.
	Area(ctx context.Context, siteID, cameraID, kind string) ([]Point, error)
	// SetArea replaces it. ErrNotFound when the camera is not in the site.
	SetArea(ctx context.Context, siteID, cameraID, kind string, pts []Point) error
	DeleteArea(ctx context.Context, siteID, cameraID, kind string) error
}
