package ports

import (
	"context"
	"time"
)

// Designated-person tracking (spec: PERSON_IDENTITY_AND_REPORTS.md,
// designated-person tracking): an operator designates one identity —
// an enrolled registry person or one anonymous appearance cluster —
// and the site's edge coordinator follows it across cameras. The
// backend is the durable middle of that loop: it holds the
// designations operators issue and the sightings the edge posts back,
// so a designation survives worker restarts (the coordinator's own
// copy is deliberately in-process only) and the trail an operator
// reads is the same one every worker contributed to.
//
// A designation names exactly one target: PersonID (a registry id,
// the UUID the swarm envelope carries for an enrolled person) or
// GlobalID (an appearance cluster id). At most one designation per
// site is active at a time — the coordinator follows one identity —
// so starting a new one ends the previous one (EndReasonSuperseded,
// or EndReasonExpired when its time box had already run out).
const (
	TrackEndOperator   = "operator"
	TrackEndSuperseded = "superseded"
	TrackEndExpired    = "expired"
)

// TrackDesignation is one operator's instruction to follow one
// identity at one site. EndedAt is nil while the designation is in
// force; a designation whose ExpiresAt has passed is no longer in
// force either — expiry is read off the clock, never a stored state,
// so a lapsed designation stops being served to the edge without
// anyone having to close it first.
type TrackDesignation struct {
	ID           string
	SiteID       string
	PersonID     string // registry id (UUID); "" for a cluster designation
	GlobalID     string // appearance cluster id; "" for a person designation
	DesignatedBy string
	DesignatedAt time.Time
	ExpiresAt    *time.Time
	EndedAt      *time.Time
	EndReason    string
}

// ActiveAt reports whether the designation is in force at a moment:
// not ended, and inside its time box when it has one.
func (d TrackDesignation) ActiveAt(at time.Time) bool {
	if d.EndedAt != nil {
		return false
	}
	return d.ExpiresAt == nil || at.Before(*d.ExpiresAt)
}

// TrackSighting is one sighting of the designated identity, posted by
// the edge coordinator: the camera, the event-clock moment, the floor
// position when the camera is calibrated, and the camera's PTZ
// capability as the topology reports it. CameraName is resolved by
// reads from the site's camera registry ("" when the camera is no
// longer registered); it is never stored.
type TrackSighting struct {
	DesignationID string
	GlobalID      string
	CameraID      string
	CameraName    string
	ObservedAt    time.Time
	FloorX        *float64
	FloorY        *float64
	PTZCapable    bool
	PersonID      string // registry id (UUID) when the sighting carries one
}

// PersonTrackingStore keeps track designations and their sightings
// inside each site's tenant scope.
type PersonTrackingStore interface {
	// StartTrackDesignation records a new designation for the site,
	// ending whichever designation was in force (its end reason is
	// "expired" when its time box had already run out, else
	// "superseded"). An unknown site — or, for a person designation, a
	// person who is not enrolled in the site — returns ErrNotFound.
	// The returned designation carries the stored id and timestamps.
	StartTrackDesignation(ctx context.Context, siteID string, d TrackDesignation) (TrackDesignation, error)
	// EndTrackDesignation closes one designation with the given
	// reason. A designation that is already ended is returned as it
	// stands (stopping is idempotent); one that does not exist in the
	// site returns ErrNotFound.
	EndTrackDesignation(ctx context.Context, siteID, designationID, reason string) (TrackDesignation, error)
	// LatestTrackDesignation returns the most recent designation for
	// one target (registry person id or cluster id) in the site,
	// active or ended, or ErrNotFound when the target was never
	// designated.
	LatestTrackDesignation(ctx context.Context, siteID, personID, globalID string) (TrackDesignation, error)
	// ActiveTrackDesignation returns the site's designation in force
	// now, or ErrNotFound when none is.
	ActiveTrackDesignation(ctx context.Context, siteID string) (TrackDesignation, error)
	// RecordTrackSighting stores one edge sighting. The sighting's
	// natural key (designation, camera, observed moment) is unique:
	// a retried delivery stores nothing twice and is not an error. A
	// designation that does not exist in the site returns
	// ErrNotFound. Sightings for an ended designation are still
	// stored — they complete that session's trail.
	RecordTrackSighting(ctx context.Context, siteID string, sg TrackSighting) error
	// ListTrackSightings returns one designation's sightings oldest
	// first, capped at limit, with camera names resolved.
	ListTrackSightings(ctx context.Context, siteID, designationID string, limit int) ([]TrackSighting, error)
}
