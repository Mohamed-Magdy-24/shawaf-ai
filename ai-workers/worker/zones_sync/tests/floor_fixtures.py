"""Shared fixtures: one small, exact floor world for the zones tests.

The calibration maps a 640x360 image onto a 6.4 x 3.6 m floor:
``floor_x = 0.01 * px``, ``floor_y = 3.6 - 0.01 * py``. A person's
floor position is their bbox foot point (bottom-centre), so
:func:`person_at` builds the bbox whose feet stand at a floor point.

The world holds one restricted zone in the corner
(x 4.5-6.2, y 0.2-1.6) and one door across the lower middle
(outer tripwire y=1.0, inner tripwire y=1.8, inside towards +y).
"""

from worker.inference import Detection

IMAGE_W, IMAGE_H = 640, 360

HOMOGRAPHY = [[0.01, 0.0, 0.0], [0.0, -0.01, 3.6], [0.0, 0.0, 1.0]]

CORRESPONDENCES = [
    {"image": [0, 360], "floor": [0.0, 0.0]},
    {"image": [640, 360], "floor": [6.4, 0.0]},
    {"image": [640, 0], "floor": [6.4, 3.6]},
    {"image": [0, 0], "floor": [0.0, 3.6]},
]

ZONE = {
    "id": "restricted-1",
    "type": "restricted_entry",
    "name": "Restricted corner",
    "polygon": [[4.5, 0.2], [6.2, 0.2], [6.2, 1.6], [4.5, 1.6]],
    "schedule": {"windows": []},
    "hysteresis_m": 0.3,
    "min_dwell_sec": 2.0,
}

DOOR = {
    "id": "door-1",
    "name": "Side door",
    "outer_line": {"a": [2.0, 1.0], "b": [4.0, 1.0]},
    "inner_line": {"a": [2.0, 1.8], "b": [4.0, 1.8]},
    "inside_point": [3.0, 3.0],
    "loiter_sec": 10.0,
    "tailgate_window_sec": 1.5,
    "badge_controlled": False,
}

DWELL_DOOR = dict(DOOR, id="bathroom-1", kind="dwell", dwell_threshold_min=1, dwell_alert_inbox=True)


def calibration_document(camera_id="cam-1", homography="served"):
    """One calibration envelope. homography: "served" | "null" | "absent"."""
    calibration = {"camera_id": camera_id, "correspondences": CORRESPONDENCES}
    if homography == "served":
        calibration["homography"] = HOMOGRAPHY
        calibration["reprojection"] = {"rms_m": 0.01, "max_m": 0.03, "points": 4}
    elif homography == "null":
        calibration["homography"] = None
        calibration["reprojection"] = None
    return {"calibration": calibration}


def documents(zones=None, doors=None, calibrations=None):
    """The combined fetch documents the sync client consumes."""
    return {
        "zones": {"zones": [ZONE] if zones is None else zones},
        "doors": {"doors": [DOOR] if doors is None else doors},
        "calibrations": {"cam-1": calibration_document()} if calibrations is None else calibrations,
    }


def person_at(floor_x, floor_y, track_id=1):
    """A person Detection whose feet stand at the given floor point."""
    px = floor_x / 0.01
    py = IMAGE_H - floor_y / 0.01
    return Detection(px - 10, py - 40, px + 10, py, "person", 0.9, 0, track_id=track_id)
