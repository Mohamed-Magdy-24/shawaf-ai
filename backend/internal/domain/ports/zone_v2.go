package ports

import (
	"context"
	"errors"
)

// ErrConflict is returned when a create names a record that already exists
// in the caller's site.
var ErrConflict = errors.New("already exists")

// FloorPoint is one position on the shared factory floor map, in metres.
// Zone Engine v2 defines every spatial rule on the floor plane, never in
// image pixels (see ai-workers/worker/zones_v2).
type FloorPoint struct {
	X, Y float64
}

// ZoneScheduleWindow is one recurring active window of a floor zone, in
// local wall-clock time. Days holds weekday numbers (Monday=0 .. Sunday=6);
// nil means every day. Times are minutes since midnight, start inclusive,
// end exclusive; an end at or before the start wraps past midnight.
type ZoneScheduleWindow struct {
	Days     []int
	StartMin int
	EndMin   int
}

// FloorZone is a polygon on the shared floor map, mirroring
// worker.zones_v2.zones.Zone field for field. An empty Schedule means the
// zone is always active.
type FloorZone struct {
	ID          string
	Type        string
	Name        string
	Polygon     []FloorPoint
	Schedule    []ZoneScheduleWindow
	HysteresisM float64
	MinDwellSec float64
}

// FloorDoor is a dual-tripwire door on the floor plane, mirroring
// worker.zones_v2.doors.Door: an outer and an inner line plus a point
// known to be inside, which orients both lines. Name is the operator's
// display label for the door; it plays no part in the crossing logic.
type FloorDoor struct {
	ID                string
	Name              string
	OuterA, OuterB    FloorPoint
	InnerA, InnerB    FloorPoint
	InsidePoint       FloorPoint
	LoiterSec         float64
	TailgateWindowSec float64
	BadgeControlled   bool
	// Kind is what the door is for: DoorKindEntrance (default),
	// DoorKindRestricted or DoorKindDwell (migration 00037). Dwell doors
	// open a dwell episode on entry and close it on exit.
	Kind string
	// DwellThresholdMin is a dwell door's flagged stay length, in
	// minutes. Nil on non-dwell doors and on dwell doors an operator has
	// not set a threshold for (the handlers refuse the latter).
	DwellThresholdMin *int
	// DwellAlertInbox asks for an inbox alert when a dwell stay passes
	// the threshold; off means over-threshold stays are report-only.
	DwellAlertInbox bool
}

// Door kinds (floor_doors.kind, migration 00037).
const (
	DoorKindEntrance   = "entrance"
	DoorKindRestricted = "restricted"
	DoorKindDwell      = "dwell"
)

// FloorCorrespondence pairs one image pixel position with the floor
// position it shows. A camera calibration needs at least four of them,
// not collinear, to estimate the image->floor homography.
type FloorCorrespondence struct {
	Image FloorPoint
	Floor FloorPoint
}

// CameraCalibration is the stored calibration of one camera.
type CameraCalibration struct {
	CameraID        string
	Correspondences []FloorCorrespondence
}

// ZoneV2Store keeps floor zones, doors and camera calibrations inside the
// tenant scope.
type ZoneV2Store interface {
	ListFloorZones(ctx context.Context, siteID string) ([]FloorZone, error)
	// FloorZone returns ErrNotFound when the zone is not in the site.
	FloorZone(ctx context.Context, siteID, zoneID string) (FloorZone, error)
	// CreateFloorZone returns ErrConflict when the id is taken in the site.
	CreateFloorZone(ctx context.Context, siteID string, z FloorZone) error
	// PutFloorZone creates or replaces the zone with the same id.
	PutFloorZone(ctx context.Context, siteID string, z FloorZone) error
	DeleteFloorZone(ctx context.Context, siteID, zoneID string) error

	ListFloorDoors(ctx context.Context, siteID string) ([]FloorDoor, error)
	// FloorDoor returns ErrNotFound when the door is not in the site.
	FloorDoor(ctx context.Context, siteID, doorID string) (FloorDoor, error)
	// CreateFloorDoor returns ErrConflict when the id is taken in the site.
	CreateFloorDoor(ctx context.Context, siteID string, d FloorDoor) error
	// PutFloorDoor creates or replaces the door with the same id.
	PutFloorDoor(ctx context.Context, siteID string, d FloorDoor) error
	DeleteFloorDoor(ctx context.Context, siteID, doorID string) error

	// Calibration returns ErrNotFound when the camera has no calibration.
	Calibration(ctx context.Context, siteID, cameraID string) (CameraCalibration, error)
	// SetCalibration returns ErrNotFound when the camera is not in the site.
	SetCalibration(ctx context.Context, siteID, cameraID string, c CameraCalibration) error
	DeleteCalibration(ctx context.Context, siteID, cameraID string) error
}
