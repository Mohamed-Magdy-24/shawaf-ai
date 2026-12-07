"""Ground-plane geometry: homography calibration, projection, foot points.

Zone Engine v2 defines every spatial rule on the factory floor, not on the
camera image (see docs design: FEATURES_AND_ARCHITECTURE §2). This module is
the math that makes that possible:

- Each camera is calibrated once with 4+ correspondences between image pixels
  and known floor positions, giving a homography H (image -> floor, metres).
- A person is located by the bottom-centre of their bounding box (their feet),
  the same footpoint convention `worker.rules.check_bbox_intrusion` already
  uses, projected through H onto the floor.

Pure functions on plain tuples plus numpy for the linear algebra, so the whole
module is unit-testable with no camera, model or I/O involved.
"""
from typing import List, Sequence, Tuple

import numpy as np

Point = Tuple[float, float]
BBox = Tuple[float, float, float, float]

_MIN_CORRESPONDENCES = 4


def _normalisation_transform(points: np.ndarray) -> np.ndarray:
    """Hartley normalisation: centre the points and scale mean distance to sqrt(2).

    DLT homography estimation is badly conditioned on raw pixel coordinates;
    normalising both point sets first is what makes the SVD solution stable.
    """
    centroid = points.mean(axis=0)
    shifted = points - centroid
    mean_dist = float(np.mean(np.linalg.norm(shifted, axis=1)))
    if mean_dist == 0.0:
        raise ValueError("correspondence points are all identical")
    scale = np.sqrt(2.0) / mean_dist
    return np.array([
        [scale, 0.0, -scale * centroid[0]],
        [0.0, scale, -scale * centroid[1]],
        [0.0, 0.0, 1.0],
    ])


def _apply_transform(transform: np.ndarray, points: np.ndarray) -> np.ndarray:
    homogeneous = np.hstack([points, np.ones((points.shape[0], 1))])
    projected = (transform @ homogeneous.T).T
    return projected[:, :2] / projected[:, 2:3]


def estimate_homography(image_points: Sequence[Point],
                        floor_points: Sequence[Point]) -> np.ndarray:
    """Estimate the 3x3 homography mapping image pixels to floor metres.

    `image_points[i]` is the pixel location of the floor position
    `floor_points[i]`; at least 4 correspondences are required and they must
    not be collinear. Returns H scaled so H[2, 2] == 1.
    """
    if len(image_points) != len(floor_points):
        raise ValueError("image_points and floor_points must have the same length")
    if len(image_points) < _MIN_CORRESPONDENCES:
        raise ValueError(
            f"homography needs at least {_MIN_CORRESPONDENCES} correspondences, "
            f"got {len(image_points)}")

    src = np.asarray(image_points, dtype=float)
    dst = np.asarray(floor_points, dtype=float)
    if src.shape != dst.shape or src.ndim != 2 or src.shape[1] != 2:
        raise ValueError("correspondences must be (x, y) point pairs")

    t_src = _normalisation_transform(src)
    t_dst = _normalisation_transform(dst)
    src_n = _apply_transform(t_src, src)
    dst_n = _apply_transform(t_dst, dst)

    rows = []
    for (x, y), (fx, fy) in zip(src_n, dst_n):
        rows.append([-x, -y, -1.0, 0.0, 0.0, 0.0, fx * x, fx * y, fx])
        rows.append([0.0, 0.0, 0.0, -x, -y, -1.0, fy * x, fy * y, fy])
    a = np.asarray(rows, dtype=float)
    if np.linalg.matrix_rank(a) < 8:
        raise ValueError("correspondence points are degenerate (collinear or duplicated)")

    _, _, vt = np.linalg.svd(a)
    h_norm = vt[-1].reshape(3, 3)
    homography = np.linalg.inv(t_dst) @ h_norm @ t_src
    if abs(homography[2, 2]) < 1e-12:
        raise ValueError("estimated homography is singular")
    return homography / homography[2, 2]


def project_point(homography: np.ndarray, point: Point) -> Point:
    """Project one image pixel point to floor coordinates (metres)."""
    x, y = point
    w = homography[2, 0] * x + homography[2, 1] * y + homography[2, 2]
    if abs(w) < 1e-12:
        raise ValueError(f"point {point} projects to infinity (on the horizon line)")
    fx = (homography[0, 0] * x + homography[0, 1] * y + homography[0, 2]) / w
    fy = (homography[1, 0] * x + homography[1, 1] * y + homography[1, 2]) / w
    return (float(fx), float(fy))


def project_points(homography: np.ndarray, points: Sequence[Point]) -> List[Point]:
    """Project several image pixel points to floor coordinates (metres)."""
    return [project_point(homography, p) for p in points]


def invert_homography(homography: np.ndarray) -> np.ndarray:
    """The inverse mapping (floor -> image), normalised so H[2, 2] == 1."""
    inverse = np.linalg.inv(homography)
    if abs(inverse[2, 2]) < 1e-12:
        raise ValueError("homography inverse is singular")
    return inverse / inverse[2, 2]


def foot_point(bbox: BBox) -> Point:
    """Bottom-centre of a bounding box: where the person's feet meet the floor.

    bbox is (x1, y1, x2, y2). This matches the footpoint that
    `worker.rules.check_bbox_intrusion` and the evidence drawing already use.
    """
    x1, _y1, x2, y2 = bbox
    return ((x1 + x2) / 2.0, float(y2))


def bbox_floor_point(homography: np.ndarray, bbox: BBox) -> Point:
    """Floor position (metres) of a detection: its foot point, projected."""
    return project_point(homography, foot_point(bbox))


def point_in_polygon(point: Point, polygon: Sequence[Point]) -> bool:
    """Ray casting: is the point strictly inside the polygon?

    Same algorithm as `worker.rules.point_in_polygon`, kept here so this
    package stays free of the legacy module's inference imports.
    """
    x, y = point
    n = len(polygon)
    if n < 3:
        return False
    inside = False
    p1x, p1y = polygon[0]
    for i in range(n + 1):
        p2x, p2y = polygon[i % n]
        if y > min(p1y, p2y):
            if y <= max(p1y, p2y):
                if x <= max(p1x, p2x):
                    xinters = None
                    if p1y != p2y:
                        xinters = (y - p1y) * (p2x - p1x) / (p2y - p1y) + p1x
                    if p1x == p2x or xinters is None or x <= xinters:
                        inside = not inside
        p1x, p1y = p2x, p2y
    return inside


def _point_segment_distance(point: Point, a: Point, b: Point) -> float:
    px, py = point
    ax, ay = a
    bx, by = b
    dx, dy = bx - ax, by - ay
    length_sq = dx * dx + dy * dy
    if length_sq == 0.0:
        return float(np.hypot(px - ax, py - ay))
    t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / length_sq))
    return float(np.hypot(px - (ax + t * dx), py - (ay + t * dy)))


def signed_distance_to_polygon(point: Point, polygon: Sequence[Point]) -> float:
    """Distance in metres from the point to the polygon boundary.

    Positive when the point is inside the polygon, negative when outside,
    zero on the edge. Zone hysteresis works on this: a foot point has to be
    at least the hysteresis depth *inside* the boundary before the zone
    believes it, so measurement noise near an edge cannot flicker state.
    """
    if len(polygon) < 3:
        raise ValueError("a polygon needs at least 3 points")
    distance = min(
        _point_segment_distance(point, polygon[i], polygon[(i + 1) % len(polygon)])
        for i in range(len(polygon))
    )
    return distance if point_in_polygon(point, polygon) else -distance
