package zonesv2

import (
	"math"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// The tests in this file port ai-workers/worker/zones_v2/tests/
// test_geometry.py's HomographyTest one for one: same ground-truth camera,
// same floor points, same 1e-6 tolerances. They are the correctness gate
// for the port — the backend's calibration answers must agree with the
// worker's geometry.

var hTrue = Matrix3{
	{0.0210, 0.0042, -9.10},
	{0.0011, 0.0058, -2.65},
	{0.00042, 0.00113, 1.0},
}

func pt(x, y float64) ports.FloorPoint { return ports.FloorPoint{X: x, Y: y} }

var floorPoints = []ports.FloorPoint{
	pt(0.0, 0.0), pt(10.0, 0.0), pt(10.0, 8.0), pt(0.0, 8.0),
	pt(5.0, 4.0), pt(2.5, 6.5), pt(7.5, 1.5),
}

func applyH(h Matrix3, p ports.FloorPoint) ports.FloorPoint {
	w := h[2][0]*p.X + h[2][1]*p.Y + h[2][2]
	return ports.FloorPoint{
		X: (h[0][0]*p.X + h[0][1]*p.Y + h[0][2]) / w,
		Y: (h[1][0]*p.X + h[1][1]*p.Y + h[1][2]) / w,
	}
}

func imagePoints(t *testing.T) []ports.FloorPoint {
	t.Helper()
	floorToImage, err := InvertHomography(hTrue)
	if err != nil {
		t.Fatalf("invert ground truth: %v", err)
	}
	out := make([]ports.FloorPoint, len(floorPoints))
	for i, p := range floorPoints {
		out[i] = applyH(floorToImage, p)
	}
	return out
}

func assertMatrixClose(t *testing.T, got, want Matrix3, tol float64) {
	t.Helper()
	for i := 0; i < 3; i++ {
		for j := 0; j < 3; j++ {
			if math.Abs(got[i][j]-want[i][j]) > tol {
				t.Fatalf("H[%d][%d] = %v, want %v (tol %v)", i, j, got[i][j], want[i][j], tol)
			}
		}
	}
}

func assertPointClose(t *testing.T, got, want ports.FloorPoint, tol float64) {
	t.Helper()
	if math.Abs(got.X-want.X) > tol || math.Abs(got.Y-want.Y) > tol {
		t.Fatalf("point = (%v, %v), want (%v, %v) (tol %v)", got.X, got.Y, want.X, want.Y, tol)
	}
}

func TestHomographyProjectionRoundTrip(t *testing.T) {
	images := imagePoints(t)
	h, err := EstimateHomography(images, floorPoints)
	if err != nil {
		t.Fatalf("estimate: %v", err)
	}
	// The estimate recovers the ground-truth mapping (both are normalised
	// to H[2][2] == 1, so they must agree directly).
	assertMatrixClose(t, h, hTrue, 1e-6)
	// And a point that played no part in the fit projects correctly.
	probeFloor := pt(3.25, 5.75)
	floorToImage, err := InvertHomography(hTrue)
	if err != nil {
		t.Fatalf("invert ground truth: %v", err)
	}
	projected, err := ProjectPoint(h, applyH(floorToImage, probeFloor))
	if err != nil {
		t.Fatalf("project probe: %v", err)
	}
	assertPointClose(t, projected, probeFloor, 1e-6)
	// Full round trip: floor -> image -> floor lands back at the start.
	invH, err := InvertHomography(h)
	if err != nil {
		t.Fatalf("invert estimate: %v", err)
	}
	back, err := ProjectPoint(h, applyH(invH, probeFloor))
	if err != nil {
		t.Fatalf("project round trip: %v", err)
	}
	assertPointClose(t, back, probeFloor, 1e-6)
}

func TestHomographyExactlyFourPointsIsEnough(t *testing.T) {
	images := imagePoints(t)
	h, err := EstimateHomography(images[:4], floorPoints[:4])
	if err != nil {
		t.Fatalf("estimate from 4 points: %v", err)
	}
	projected, err := ProjectPoint(h, images[4])
	if err != nil {
		t.Fatalf("project: %v", err)
	}
	assertPointClose(t, projected, floorPoints[4], 1e-6)
}

func TestHomographyTooFewPointsRejected(t *testing.T) {
	images := imagePoints(t)
	if _, err := EstimateHomography(images[:3], floorPoints[:3]); err == nil {
		t.Fatal("3 correspondences must be rejected")
	}
}

func TestHomographyMismatchedLengthsRejected(t *testing.T) {
	images := imagePoints(t)
	if _, err := EstimateHomography(images, floorPoints[:len(floorPoints)-1]); err == nil {
		t.Fatal("mismatched lengths must be rejected")
	}
}

func TestHomographyCollinearPointsRejected(t *testing.T) {
	collinear := make([]ports.FloorPoint, 5)
	for i := range collinear {
		collinear[i] = pt(float64(i), float64(i))
	}
	if _, err := EstimateHomography(collinear, collinear); err == nil {
		t.Fatal("collinear points must be rejected")
	}
}

func TestHomographyIdenticalPointsRejected(t *testing.T) {
	same := make([]ports.FloorPoint, 5)
	for i := range same {
		same[i] = pt(7, 7)
	}
	if _, err := EstimateHomography(same, floorPoints[:5]); err == nil {
		t.Fatal("identical image points must be rejected")
	}
	if _, err := EstimateHomography(imagePoints(t)[:5], same); err == nil {
		t.Fatal("identical floor points must be rejected")
	}
}

func TestReprojectionOfExactFitIsZero(t *testing.T) {
	// 100 px == 5 m in x, 80 px == 4 m in y: a pure 0.05 scale.
	h := Matrix3{{0.05, 0, 0}, {0, 0.05, 0}, {0, 0, 1}}
	correspondences := []ports.FloorCorrespondence{
		{Image: pt(0, 0), Floor: pt(0, 0)},
		{Image: pt(100, 0), Floor: pt(5, 0)},
		{Image: pt(100, 80), Floor: pt(5, 4)},
		{Image: pt(0, 80), Floor: pt(0, 4)},
	}
	rms, maxErr, err := Reprojection(h, correspondences)
	if err != nil {
		t.Fatalf("reprojection: %v", err)
	}
	if rms != 0 || maxErr != 0 {
		t.Fatalf("exact fit must have zero error, got rms=%v max=%v", rms, maxErr)
	}
}

func TestReprojectionMeasuresKnownError(t *testing.T) {
	h := Matrix3{{0.05, 0, 0}, {0, 0.05, 0}, {0, 0, 1}}
	correspondences := []ports.FloorCorrespondence{
		{Image: pt(0, 0), Floor: pt(0, 0)},
		{Image: pt(100, 0), Floor: pt(5, 0)},
		{Image: pt(100, 80), Floor: pt(5, 4)},
		{Image: pt(0, 80), Floor: pt(0, 4)},
		// Image centre projects to (2.5, 2.0); the entered floor point is
		// displaced by (0.3, 0.4), a 0.5 m error.
		{Image: pt(50, 40), Floor: pt(2.8, 2.4)},
	}
	rms, maxErr, err := Reprojection(h, correspondences)
	if err != nil {
		t.Fatalf("reprojection: %v", err)
	}
	if math.Abs(maxErr-0.5) > 1e-12 {
		t.Fatalf("max error = %v, want 0.5", maxErr)
	}
	if want := math.Sqrt(0.25 / 5); math.Abs(rms-want) > 1e-12 {
		t.Fatalf("rms = %v, want %v", rms, want)
	}
}
