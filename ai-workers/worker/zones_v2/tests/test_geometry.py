"""Tests for worker.zones_v2.geometry. Run with pytest or unittest."""
import unittest

import numpy as np

from worker.zones_v2.geometry import (
    bbox_floor_point,
    estimate_homography,
    foot_point,
    invert_homography,
    project_point,
    signed_distance_to_polygon,
)

# A plausible camera: tilted view of a floor area, in metres.
H_TRUE = np.array([
    [0.0210, 0.0042, -9.10],
    [0.0011, 0.0058, -2.65],
    [0.00042, 0.00113, 1.0],
])

FLOOR_POINTS = [
    (0.0, 0.0), (10.0, 0.0), (10.0, 8.0), (0.0, 8.0),
    (5.0, 4.0), (2.5, 6.5), (7.5, 1.5),
]


def _apply(h, point):
    x, y = point
    w = h[2, 0] * x + h[2, 1] * y + h[2, 2]
    return ((h[0, 0] * x + h[0, 1] * y + h[0, 2]) / w,
            (h[1, 0] * x + h[1, 1] * y + h[1, 2]) / w)


class HomographyTest(unittest.TestCase):
    def setUp(self):
        floor_to_image = invert_homography(H_TRUE)
        self.image_points = [_apply(floor_to_image, p) for p in FLOOR_POINTS]

    def test_projection_round_trip(self):
        h = estimate_homography(self.image_points, FLOOR_POINTS)
        # The estimate recovers the ground-truth mapping (both are
        # normalised to H[2, 2] == 1, so they must agree directly).
        np.testing.assert_allclose(h, H_TRUE, atol=1e-6)
        # And a point that played no part in the fit projects correctly.
        probe_floor = (3.25, 5.75)
        probe_image = _apply(invert_homography(H_TRUE), probe_floor)
        projected = project_point(h, probe_image)
        self.assertAlmostEqual(projected[0], probe_floor[0], delta=1e-6)
        self.assertAlmostEqual(projected[1], probe_floor[1], delta=1e-6)
        # Full round trip: floor -> image -> floor lands back at the start.
        back = project_point(h, _apply(invert_homography(h), probe_floor))
        self.assertAlmostEqual(back[0], probe_floor[0], delta=1e-6)
        self.assertAlmostEqual(back[1], probe_floor[1], delta=1e-6)

    def test_exactly_four_points_is_enough(self):
        h = estimate_homography(self.image_points[:4], FLOOR_POINTS[:4])
        projected = project_point(h, self.image_points[4])
        self.assertAlmostEqual(projected[0], FLOOR_POINTS[4][0], delta=1e-6)
        self.assertAlmostEqual(projected[1], FLOOR_POINTS[4][1], delta=1e-6)

    def test_too_few_points_rejected(self):
        with self.assertRaises(ValueError):
            estimate_homography(self.image_points[:3], FLOOR_POINTS[:3])

    def test_mismatched_lengths_rejected(self):
        with self.assertRaises(ValueError):
            estimate_homography(self.image_points, FLOOR_POINTS[:-1])

    def test_collinear_points_rejected(self):
        collinear = [(float(i), float(i)) for i in range(5)]
        with self.assertRaises(ValueError):
            estimate_homography(collinear, collinear)


class FootPointTest(unittest.TestCase):
    def test_foot_point_is_bottom_centre(self):
        self.assertEqual(foot_point((100.0, 50.0, 200.0, 300.0)), (150.0, 300.0))

    def test_bbox_floor_point_projects_the_foot(self):
        # 100 px == 1 m, no perspective: foot (150, 300) px -> (1.5, 3.0) m.
        h = np.array([[0.01, 0.0, 0.0], [0.0, 0.01, 0.0], [0.0, 0.0, 1.0]])
        self.assertEqual(bbox_floor_point(h, (100.0, 50.0, 200.0, 300.0)), (1.5, 3.0))


class SignedDistanceTest(unittest.TestCase):
    SQUARE = [(0.0, 0.0), (10.0, 0.0), (10.0, 10.0), (0.0, 10.0)]

    def test_inside_is_positive(self):
        self.assertAlmostEqual(signed_distance_to_polygon((5.0, 5.0), self.SQUARE), 5.0)

    def test_outside_is_negative(self):
        self.assertAlmostEqual(signed_distance_to_polygon((15.0, 5.0), self.SQUARE), -5.0)
        self.assertAlmostEqual(signed_distance_to_polygon((5.0, -2.0), self.SQUARE), -2.0)

    def test_on_the_edge_is_zero(self):
        self.assertAlmostEqual(signed_distance_to_polygon((10.0, 5.0), self.SQUARE), 0.0)


if __name__ == "__main__":
    unittest.main()
