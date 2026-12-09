"""The site's floor plan, parsed from edged's Zone Engine v2 payloads.

The backend owns the floor plan (zones, doors, per-camera calibrations;
migrations 00033/00035/00037). Its payloads mirror the
``worker.zones_v2`` dataclasses field for field — floor points are
``[x, y]`` pairs in metres, ids are operator-chosen labels, omitted
tuning fields take the worker's defaults — and this module is the
worker's half of that contract. The worker fetches all three as one
combined document from the zones v2 edge twin (PR #47,
``GET /api/v1/edge/zones-v2?site_id=...``, worker token), which
serves the operator routes' envelopes unchanged:

- zones: the twin's ``zones`` member is the
  ``GET /api/v1/sites/{site}/zones-v2`` answer
  ``{"zones": [floorZoneJSON, ...]}``;
- doors: the twin's ``doors`` member is the
  ``GET /api/v1/sites/{site}/doors`` answer
  ``{"doors": [floorDoorJSON, ...]}`` — ``kind``,
  ``dwell_threshold_min`` and ``dwell_alert_inbox`` exist only since
  migration 00037, so they are read defensively: an absent kind is an
  entrance door, exactly as the backend itself decodes it;
- calibration: the twin's ``calibrations`` member maps each camera
  id to the ``GET /api/v1/sites/{site}/cameras/{camera}/calibration``
  answer ``{"calibration": calibrationOut | null}``. ``calibrationOut``
  carries the stored correspondences plus, since PR #25, the
  server-computed ``homography`` (3x3 rows) and ``reprojection``
  summary; both are null when the stored points cannot anchor a
  homography. The worker prefers the served matrix and falls back to
  estimating its own from the correspondences with
  ``worker.zones_v2.geometry.estimate_homography`` (the same
  Hartley-normalised DLT the backend ports), so a calibration the
  server could not resolve still works when the points are usable —
  and a camera with neither stays uncalibrated, never guessed.

Validation mirrors the backend's own bounds (zone_v2_handlers.go):
ids of 1-100 chars, polygons of 3-512 finite points, schedule windows
in minutes since midnight, hysteresis 0-100 m, dwell 0-86400 s,
loiter 0-86400 s, tailgate window 0-3600 s, calibrations of 4-256
correspondences. Individual malformed entries are skipped with a
warning, in the counting/persons packages' fail-off voice. Identity
mismatches are not skippable: a calibration document naming a
different camera than the one it was fetched for refuses the whole
plan (:class:`PlanRefused`), because half-applied identity is worse
than a stale plan.

A plan is immutable and swapped atomically by the sync client; the
version is a content hash (see :func:`plan_version`) because these
routes serve no version or ETag of their own — the same content-hash
device the backend itself uses for the person-registry sync document.
"""

import hashlib
import json
import logging
from dataclasses import dataclass
from typing import Dict, FrozenSet, List, Optional, Sequence, Tuple

import numpy as np

from worker.zones_v2.doors import Door, LineSegment
from worker.zones_v2.geometry import Point, estimate_homography
from worker.zones_v2.zones import (
    ScheduleWindow,
    Zone,
    ZoneEngine,
    ZoneSchedule,
    ZoneType,
)

log = logging.getLogger(__name__)

# Bounds mirroring the backend's zone_v2_handlers.go validation.
MAX_COORD = 100_000.0
MAX_POLYGON_POINTS = 512
MAX_SCHEDULE_WINDOWS = 32
MAX_CORRESPONDENCES = 256
MIN_CORRESPONDENCES = 4
MAX_ID_LEN = 100
MAX_NAME_LEN = 200

ZONE_TYPES = {t.value for t in ZoneType}
DOOR_KINDS = ("entrance", "restricted", "dwell")


class PlanRefused(Exception):
    """The fetched documents must not be applied at all (identity mismatch)."""


def plan_version(documents: object) -> str:
    """Content-hash version of one combined fetch (see module docstring)."""
    canonical = json.dumps(documents, sort_keys=True, separators=(",", ":"), default=str)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


# ---------------------------------------------------------------------------
# Parsed plan objects
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class DoorSpec:
    """One floor door as served, including the 00037 kind fields.

    ``kind`` is "entrance" (the pre-00037 default), "restricted" or
    "dwell". ``dwell_threshold_min`` / ``dwell_alert_inbox`` are only
    meaningful on a dwell door — the backend clears them on any other
    kind and refuses a dwell door without a positive threshold; the
    parser keeps a threshold-less dwell door as a door machine but it
    can never produce dwell episodes (see ``dwell_door_config``).
    """

    door_id: str
    outer_line: LineSegment
    inner_line: LineSegment
    inside_point: Point
    name: str = ""
    loiter_sec: float = 10.0
    tailgate_window_sec: float = 1.5
    badge_controlled: bool = False
    kind: str = "entrance"
    dwell_threshold_min: Optional[float] = None
    dwell_alert_inbox: bool = False

    def machine(self) -> Door:
        """A fresh zones_v2 door machine for this door."""
        return Door(
            self.door_id, self.outer_line, self.inner_line, self.inside_point,
            loiter_sec=self.loiter_sec,
            tailgate_window_sec=self.tailgate_window_sec,
            badge_controlled=self.badge_controlled,
        )

    def dwell_door_config(self):
        """The persons dwell-tracker config for this door, or None.

        Only a dwell door with a positive threshold qualifies — the
        same rule the backend enforces on write. Returns a
        ``worker.persons.dwell.DwellDoorConfig`` (imported lazily so
        this module never depends on the persons package).
        """
        if self.kind != "dwell" or not self.dwell_threshold_min:
            return None
        from worker.persons.dwell import DwellDoorConfig

        return DwellDoorConfig(
            door_id=self.door_id,
            threshold_sec=float(self.dwell_threshold_min) * 60.0,
            alert_inbox=bool(self.dwell_alert_inbox),
        )


@dataclass(frozen=True)
class CalibrationSpec:
    """One camera's calibration: correspondences plus the homography.

    ``homography`` is the served matrix when the backend computed one,
    else the worker's own estimate from the correspondences, else
    None — the camera is then uncalibrated and zones v2 does not run
    on it. ``reprojection_rms_m``/``reprojection_max_m`` are the
    server's summary when served (None when the worker estimated).
    """

    camera_id: str
    correspondences: Tuple[Tuple[Point, Point], ...]
    homography: Optional[np.ndarray]
    reprojection_rms_m: Optional[float] = None
    reprojection_max_m: Optional[float] = None


@dataclass(frozen=True)
class FloorPlan:
    """One site's complete floor plan: zones, doors, calibrations."""

    version: str
    zones: Tuple[Zone, ...]
    doors: Tuple[DoorSpec, ...]
    calibrations: Dict[str, CalibrationSpec]

    def zone_engine(self) -> ZoneEngine:
        return ZoneEngine(list(self.zones))

    def door_machines(self) -> Dict[str, Door]:
        return {spec.door_id: spec.machine() for spec in self.doors}

    def homography_for(self, camera_id: str) -> Optional[np.ndarray]:
        spec = self.calibrations.get(camera_id)
        return spec.homography if spec is not None else None

    def restricted_zone_ids(self) -> Tuple[str, ...]:
        return tuple(z.zone_id for z in self.zones if z.zone_type is ZoneType.RESTRICTED_ENTRY)


# ---------------------------------------------------------------------------
# Field-level validation helpers (backend bounds, fail-off voice)
# ---------------------------------------------------------------------------


def _is_number(value: object) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _valid_coord(value: object) -> bool:
    return _is_number(value) and np.isfinite(float(value)) and abs(float(value)) <= MAX_COORD


def _point(value: object) -> Optional[Point]:
    if not isinstance(value, (list, tuple)) or len(value) != 2:
        return None
    if not _valid_coord(value[0]) or not _valid_coord(value[1]):
        return None
    return (float(value[0]), float(value[1]))


def _valid_id(value: object) -> bool:
    return isinstance(value, str) and 0 < len(value) <= MAX_ID_LEN


def _bounded_float(value: object, default: float, lo: float, hi: float) -> Optional[float]:
    """A tuning field: absent takes the default; present must be in bounds."""
    if value is None:
        return default
    if not _is_number(value) or not np.isfinite(float(value)):
        return None
    out = float(value)
    return out if lo <= out <= hi else None


# ---------------------------------------------------------------------------
# Zones
# ---------------------------------------------------------------------------


def _parse_schedule(raw: object) -> Optional[ZoneSchedule]:
    if raw is None:
        return ZoneSchedule()
    if not isinstance(raw, dict):
        return None
    windows_raw = raw.get("windows")
    if windows_raw is None:
        return ZoneSchedule()
    if not isinstance(windows_raw, list) or len(windows_raw) > MAX_SCHEDULE_WINDOWS:
        return None
    windows: List[ScheduleWindow] = []
    for entry in windows_raw:
        if not isinstance(entry, dict):
            return None
        start, end = entry.get("start_min"), entry.get("end_min")
        if not isinstance(start, int) or isinstance(start, bool) \
                or not isinstance(end, int) or isinstance(end, bool):
            return None
        if not (0 <= start <= 1439 and 0 <= end <= 1440) or start == end:
            return None
        days_raw = entry.get("days")
        days: Optional[FrozenSet[int]] = None
        if days_raw is not None:
            if not isinstance(days_raw, list) or len(days_raw) > 7:
                return None
            seen = set()
            for day in days_raw:
                if not isinstance(day, int) or isinstance(day, bool) or not 0 <= day <= 6 or day in seen:
                    return None
                seen.add(day)
            days = frozenset(seen)
        windows.append(ScheduleWindow(days=days, start_min=start, end_min=end))
    return ZoneSchedule(windows=tuple(windows))


def _parse_zone(entry: object) -> Optional[Zone]:
    if not isinstance(entry, dict):
        log.warning("floor zone ignored: not an object: %r", entry)
        return None
    zone_id = entry.get("id")
    if not _valid_id(zone_id):
        log.warning("floor zone ignored: invalid id: %r", zone_id)
        return None
    zone_type = entry.get("type")
    if zone_type not in ZONE_TYPES:
        log.warning("floor zone %s ignored: unknown type: %r", zone_id, zone_type)
        return None
    name = entry.get("name") or ""
    if not isinstance(name, str) or len(name) > MAX_NAME_LEN:
        log.warning("floor zone %s ignored: invalid name", zone_id)
        return None
    polygon_raw = entry.get("polygon")
    if not isinstance(polygon_raw, list) or not 3 <= len(polygon_raw) <= MAX_POLYGON_POINTS:
        log.warning("floor zone %s ignored: polygon needs 3-%d points", zone_id, MAX_POLYGON_POINTS)
        return None
    polygon: List[Point] = []
    for raw_point in polygon_raw:
        point = _point(raw_point)
        if point is None:
            log.warning("floor zone %s ignored: bad polygon point: %r", zone_id, raw_point)
            return None
        polygon.append(point)
    schedule = _parse_schedule(entry.get("schedule"))
    if schedule is None:
        log.warning("floor zone %s ignored: invalid schedule", zone_id)
        return None
    hysteresis = _bounded_float(entry.get("hysteresis_m"), 0.3, 0.0, 100.0)
    dwell = _bounded_float(entry.get("min_dwell_sec"), 2.0, 0.0, 86400.0)
    if hysteresis is None or dwell is None:
        log.warning("floor zone %s ignored: hysteresis_m/min_dwell_sec out of bounds", zone_id)
        return None
    try:
        return Zone(
            zone_id=str(zone_id), zone_type=ZoneType(str(zone_type)),
            polygon=tuple(polygon), name=name, schedule=schedule,
            hysteresis_m=hysteresis, min_dwell_sec=dwell,
        )
    except ValueError as exc:
        log.warning("floor zone %s ignored: %s", zone_id, exc)
        return None


def parse_zones_document(document: object) -> Optional[List[Zone]]:
    """Parse the ``{"zones": [...]}`` envelope, or None to keep the stale plan.

    None when the envelope itself is wrong; individual bad zones are
    skipped. An empty list is a legitimate plan (the operator deleted
    every zone), not an error.
    """
    if not isinstance(document, dict):
        log.warning("zones sync ignored: document is not an object")
        return None
    raw = document.get("zones")
    if not isinstance(raw, list):
        log.warning("zones sync ignored: zones is not a list")
        return None
    zones = []
    for entry in raw:
        zone = _parse_zone(entry)
        if zone is not None:
            zones.append(zone)
    return zones


# ---------------------------------------------------------------------------
# Doors
# ---------------------------------------------------------------------------


def _parse_line(raw: object) -> Optional[LineSegment]:
    if not isinstance(raw, dict):
        return None
    a, b = _point(raw.get("a")), _point(raw.get("b"))
    if a is None or b is None:
        return None
    if (b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2 < 0.01 ** 2:
        return None  # the backend refuses tripwires shorter than 1 cm
    return LineSegment(a=a, b=b)


def _parse_door(entry: object) -> Optional[DoorSpec]:
    if not isinstance(entry, dict):
        log.warning("floor door ignored: not an object: %r", entry)
        return None
    door_id = entry.get("id")
    if not _valid_id(door_id):
        log.warning("floor door ignored: invalid id: %r", door_id)
        return None
    outer = _parse_line(entry.get("outer_line"))
    inner = _parse_line(entry.get("inner_line"))
    inside = _point(entry.get("inside_point"))
    if outer is None or inner is None or inside is None:
        log.warning("floor door %s ignored: bad tripwire geometry", door_id)
        return None
    name = entry.get("name") or ""
    if not isinstance(name, str) or len(name) > MAX_NAME_LEN:
        log.warning("floor door %s ignored: invalid name", door_id)
        return None
    loiter = _bounded_float(entry.get("loiter_sec"), 10.0, 0.0, 86400.0)
    tailgate = _bounded_float(entry.get("tailgate_window_sec"), 1.5, 0.0, 3600.0)
    if loiter is None or tailgate is None:
        log.warning("floor door %s ignored: loiter_sec/tailgate_window_sec out of bounds", door_id)
        return None
    # Kind fields (migration 00037), read defensively: an absent or
    # unrecognised kind is an entrance door, as the backend decodes it;
    # the dwell settings mean something only on a dwell door.
    kind = entry.get("kind")
    if kind not in DOOR_KINDS:
        if kind not in (None, ""):
            log.warning("floor door %s: unknown kind %r treated as entrance", door_id, kind)
        kind = "entrance"
    threshold: Optional[float] = None
    alert_inbox = False
    if kind == "dwell":
        raw_threshold = entry.get("dwell_threshold_min")
        if _is_number(raw_threshold) and float(raw_threshold) > 0:
            threshold = float(raw_threshold)
        else:
            log.warning(
                "floor door %s is a dwell door without a positive dwell_threshold_min; "
                "it will run as a door machine but produce no dwell episodes", door_id)
        alert_inbox = entry.get("dwell_alert_inbox") is True
    return DoorSpec(
        door_id=str(door_id), outer_line=outer, inner_line=inner, inside_point=inside,
        name=name, loiter_sec=loiter, tailgate_window_sec=tailgate,
        badge_controlled=entry.get("badge_controlled") is True,
        kind=str(kind), dwell_threshold_min=threshold, dwell_alert_inbox=alert_inbox,
    )


def parse_doors_document(document: object) -> Optional[List[DoorSpec]]:
    """Parse the ``{"doors": [...]}`` envelope, or None to keep the stale plan."""
    if not isinstance(document, dict):
        log.warning("doors sync ignored: document is not an object")
        return None
    raw = document.get("doors")
    if not isinstance(raw, list):
        log.warning("doors sync ignored: doors is not a list")
        return None
    doors = []
    for entry in raw:
        door = _parse_door(entry)
        if door is not None:
            doors.append(door)
    return doors


# ---------------------------------------------------------------------------
# Calibrations
# ---------------------------------------------------------------------------


def _parse_homography(raw: object) -> Optional[np.ndarray]:
    """The served 3x3 matrix, or None when absent/unusable."""
    if raw is None:
        return None
    try:
        matrix = np.asarray(raw, dtype=float)
    except (TypeError, ValueError):
        return None
    if matrix.shape != (3, 3) or not np.all(np.isfinite(matrix)):
        return None
    if abs(float(matrix[2, 2])) < 1e-12:
        return None
    return matrix / float(matrix[2, 2])


def parse_calibration_document(document: object, expected_camera_id: str) -> Optional[CalibrationSpec]:
    """Parse one ``{"calibration": ...}`` answer for one camera.

    Returns None when the camera is simply uncalibrated (a null
    calibration is a normal state, not an error). Raises
    :class:`PlanRefused` when the document names a different camera:
    identity mismatches refuse the whole sync.
    """
    if not isinstance(document, dict) or "calibration" not in document:
        log.warning("calibration sync ignored for %s: malformed envelope", expected_camera_id)
        raise PlanRefused(f"calibration document for {expected_camera_id} is malformed")
    raw = document["calibration"]
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise PlanRefused(f"calibration document for {expected_camera_id} is not an object")
    camera_id = raw.get("camera_id")
    if camera_id is not None and str(camera_id) != expected_camera_id:
        raise PlanRefused(
            f"calibration document names camera {camera_id!r}, fetched for {expected_camera_id!r}")
    pairs_raw = raw.get("correspondences")
    if not isinstance(pairs_raw, list) or not MIN_CORRESPONDENCES <= len(pairs_raw) <= MAX_CORRESPONDENCES:
        log.warning(
            "calibration for %s ignored: needs %d-%d correspondences",
            expected_camera_id, MIN_CORRESPONDENCES, MAX_CORRESPONDENCES)
        return None
    pairs: List[Tuple[Point, Point]] = []
    for entry in pairs_raw:
        if not isinstance(entry, dict):
            log.warning("calibration for %s ignored: bad correspondence: %r", expected_camera_id, entry)
            return None
        image, floor = _point(entry.get("image")), _point(entry.get("floor"))
        if image is None or floor is None:
            log.warning("calibration for %s ignored: bad correspondence point", expected_camera_id)
            return None
        pairs.append((image, floor))
    homography = _parse_homography(raw.get("homography"))
    rms = max_err = None
    reprojection = raw.get("reprojection")
    if isinstance(reprojection, dict):
        if _is_number(reprojection.get("rms_m")):
            rms = float(reprojection["rms_m"])
        if _is_number(reprojection.get("max_m")):
            max_err = float(reprojection["max_m"])
    if homography is None:
        # The server could not resolve this calibration (or served no
        # matrix): estimate the worker's own from the correspondences.
        try:
            homography = estimate_homography(
                [image for image, _ in pairs], [floor for _, floor in pairs])
        except ValueError as exc:
            log.warning("calibration for %s unusable: %s", expected_camera_id, exc)
            return None
    return CalibrationSpec(
        camera_id=expected_camera_id, correspondences=tuple(pairs),
        homography=homography, reprojection_rms_m=rms, reprojection_max_m=max_err,
    )


# ---------------------------------------------------------------------------
# Combined document -> plan
# ---------------------------------------------------------------------------


def build_plan(documents: object) -> Optional[FloorPlan]:
    """Assemble one combined fetch into a :class:`FloorPlan`, or None.

    ``documents`` is ``{"zones": <zones envelope>, "doors": <doors
    envelope>, "calibrations": {camera_id: <calibration envelope>}}``
    — the combined document the zones v2 edge twin serves in one GET
    (extra top-level keys such as ``site_id`` / ``version`` are
    ignored here). None (keep the stale plan) when any envelope is
    malformed or a calibration names the wrong camera. A served
    ``site_id`` is cross-checked by the client before this is called
    (see client.py).
    """
    if not isinstance(documents, dict):
        log.warning("floor plan sync ignored: combined document is not an object")
        return None
    zones = parse_zones_document(documents.get("zones"))
    if zones is None:
        return None
    doors = parse_doors_document(documents.get("doors"))
    if doors is None:
        return None
    calibrations: Dict[str, CalibrationSpec] = {}
    raw_calibrations = documents.get("calibrations") or {}
    if not isinstance(raw_calibrations, dict):
        log.warning("floor plan sync ignored: calibrations is not an object")
        return None
    try:
        for camera_id, document in raw_calibrations.items():
            spec = parse_calibration_document(document, str(camera_id))
            if spec is not None:
                calibrations[spec.camera_id] = spec
    except PlanRefused as exc:
        log.warning("floor plan sync refused: %s", exc)
        return None
    return FloorPlan(
        version=plan_version(documents),
        zones=tuple(zones), doors=tuple(doors), calibrations=calibrations,
    )
