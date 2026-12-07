// Package zonesv2 is the Go port of the Zone Engine v2 ground-plane
// geometry (ai-workers/worker/zones_v2/geometry.py). A camera is calibrated
// once with 4+ correspondences between image pixels and known floor
// positions, giving a homography H (image -> floor, metres); the backend
// recomputes H from the stored correspondences so calibration responses can
// carry the matrix and its reprojection sanity numbers, computed with the
// exact algorithm the worker uses (Hartley-normalised DLT), so the API and
// the worker always agree on what a calibration means.
package zonesv2

import (
	"errors"
	"fmt"
	"math"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

// Matrix3 is a 3x3 homography, normalised so element [2][2] == 1.
type Matrix3 [3][3]float64

// MinCorrespondences is the engine's minimum for a homography estimate.
const MinCorrespondences = 4

// floatEps mirrors numpy's float64 machine epsilon, used by its
// matrix_rank tolerance.
const floatEps = 2.220446049250313e-16

// normalisationTransform is Hartley normalisation: centre the points and
// scale the mean distance to sqrt(2). DLT estimation is badly conditioned
// on raw pixel coordinates; normalising both point sets first is what makes
// the solution stable.
func normalisationTransform(points []ports.FloorPoint) (Matrix3, error) {
	var cx, cy float64
	for _, p := range points {
		cx += p.X
		cy += p.Y
	}
	cx /= float64(len(points))
	cy /= float64(len(points))
	var meanDist float64
	for _, p := range points {
		meanDist += math.Hypot(p.X-cx, p.Y-cy)
	}
	meanDist /= float64(len(points))
	if meanDist == 0 {
		return Matrix3{}, errors.New("correspondence points are all identical")
	}
	scale := math.Sqrt(2) / meanDist
	return Matrix3{
		{scale, 0, -scale * cx},
		{0, scale, -scale * cy},
		{0, 0, 1},
	}, nil
}

func applyTransform(t Matrix3, points []ports.FloorPoint) [][2]float64 {
	out := make([][2]float64, len(points))
	for i, p := range points {
		w := t[2][0]*p.X + t[2][1]*p.Y + t[2][2]
		out[i] = [2]float64{
			(t[0][0]*p.X + t[0][1]*p.Y + t[0][2]) / w,
			(t[1][0]*p.X + t[1][1]*p.Y + t[1][2]) / w,
		}
	}
	return out
}

func multiply(a, b Matrix3) Matrix3 {
	var out Matrix3
	for i := 0; i < 3; i++ {
		for j := 0; j < 3; j++ {
			out[i][j] = a[i][0]*b[0][j] + a[i][1]*b[1][j] + a[i][2]*b[2][j]
		}
	}
	return out
}

// invert returns the matrix inverse; a zero determinant is an error, where
// numpy would raise LinAlgError.
func invert(m Matrix3) (Matrix3, error) {
	a, b, c := m[0][0], m[0][1], m[0][2]
	d, e, f := m[1][0], m[1][1], m[1][2]
	g, h, i := m[2][0], m[2][1], m[2][2]
	det := a*(e*i-f*h) - b*(d*i-f*g) + c*(d*h-e*g)
	if det == 0 {
		return Matrix3{}, errors.New("matrix is singular")
	}
	return Matrix3{
		{(e*i - f*h) / det, (c*h - b*i) / det, (b*f - c*e) / det},
		{(f*g - d*i) / det, (a*i - c*g) / det, (c*d - a*f) / det},
		{(d*h - e*g) / det, (b*g - a*h) / det, (a*e - b*d) / det},
	}, nil
}

// smallestSingularVector solves the DLT system a·h = 0 by one-sided Jacobi
// orthogonalisation of a's columns: it returns the right singular vector
// belonging to the smallest singular value (the DLT solution, row-major)
// and the rank of a under numpy's matrix_rank tolerance
// (sigma_max * max(rows, cols) * eps).
func smallestSingularVector(a [][]float64) ([]float64, int) {
	rows := len(a)
	cols := len(a[0])
	// w holds a working copy of a whose columns are rotated towards
	// orthogonality; v accumulates the rotations (the right singular
	// vectors end up as its columns).
	w := make([][]float64, rows)
	for i := range a {
		w[i] = append([]float64(nil), a[i]...)
	}
	var v [9][9]float64
	for i := 0; i < cols; i++ {
		v[i][i] = 1
	}
	for sweep := 0; sweep < 100; sweep++ {
		off := false
		for p := 0; p < cols; p++ {
			for q := p + 1; q < cols; q++ {
				var alpha, beta, gamma float64
				for i := 0; i < rows; i++ {
					alpha += w[i][p] * w[i][p]
					beta += w[i][q] * w[i][q]
					gamma += w[i][p] * w[i][q]
				}
				if alpha == 0 || beta == 0 {
					continue
				}
				if math.Abs(gamma) <= 1e-14*math.Sqrt(alpha*beta) {
					continue
				}
				off = true
				zeta := (beta - alpha) / (2 * gamma)
				t := 1 / (math.Abs(zeta) + math.Sqrt(1+zeta*zeta))
				if zeta < 0 {
					t = -t
				}
				c := 1 / math.Sqrt(1+t*t)
				s := c * t
				for i := 0; i < rows; i++ {
					wp, wq := w[i][p], w[i][q]
					w[i][p] = c*wp - s*wq
					w[i][q] = s*wp + c*wq
				}
				for i := 0; i < cols; i++ {
					vp, vq := v[i][p], v[i][q]
					v[i][p] = c*vp - s*vq
					v[i][q] = s*vp + c*vq
				}
			}
		}
		if !off {
			break
		}
	}
	sigma := make([]float64, cols)
	sigmaMax, smallest := 0.0, 0
	for j := 0; j < cols; j++ {
		var sum float64
		for i := 0; i < rows; i++ {
			sum += w[i][j] * w[i][j]
		}
		sigma[j] = math.Sqrt(sum)
		if sigma[j] > sigmaMax {
			sigmaMax = sigma[j]
		}
		if sigma[j] < sigma[smallest] {
			smallest = j
		}
	}
	tol := sigmaMax * math.Max(float64(rows), float64(cols)) * floatEps
	rank := 0
	for _, s := range sigma {
		if s > tol {
			rank++
		}
	}
	h := make([]float64, cols)
	for i := 0; i < cols; i++ {
		h[i] = v[i][smallest]
	}
	return h, rank
}

// EstimateHomography estimates the 3x3 homography mapping image pixels to
// floor metres. imagePoints[i] is the pixel location of the floor position
// floorPoints[i]; at least 4 correspondences are required and they must not
// be collinear. Returns H scaled so H[2][2] == 1. A faithful port of
// geometry.estimate_homography.
func EstimateHomography(imagePoints, floorPoints []ports.FloorPoint) (Matrix3, error) {
	if len(imagePoints) != len(floorPoints) {
		return Matrix3{}, errors.New("image_points and floor_points must have the same length")
	}
	if len(imagePoints) < MinCorrespondences {
		return Matrix3{}, fmt.Errorf("homography needs at least %d correspondences, got %d", MinCorrespondences, len(imagePoints))
	}
	tSrc, err := normalisationTransform(imagePoints)
	if err != nil {
		return Matrix3{}, err
	}
	tDst, err := normalisationTransform(floorPoints)
	if err != nil {
		return Matrix3{}, err
	}
	srcN := applyTransform(tSrc, imagePoints)
	dstN := applyTransform(tDst, floorPoints)
	a := make([][]float64, 0, 2*len(imagePoints))
	for i := range srcN {
		x, y := srcN[i][0], srcN[i][1]
		fx, fy := dstN[i][0], dstN[i][1]
		a = append(a, []float64{-x, -y, -1, 0, 0, 0, fx * x, fx * y, fx})
		a = append(a, []float64{0, 0, 0, -x, -y, -1, fy * x, fy * y, fy})
	}
	hVec, rank := smallestSingularVector(a)
	if rank < 8 {
		return Matrix3{}, errors.New("correspondence points are degenerate (collinear or duplicated)")
	}
	hNorm := Matrix3{
		{hVec[0], hVec[1], hVec[2]},
		{hVec[3], hVec[4], hVec[5]},
		{hVec[6], hVec[7], hVec[8]},
	}
	tDstInv, err := invert(tDst)
	if err != nil {
		return Matrix3{}, err
	}
	h := multiply(multiply(tDstInv, hNorm), tSrc)
	if math.Abs(h[2][2]) < 1e-12 {
		return Matrix3{}, errors.New("estimated homography is singular")
	}
	for i := 0; i < 3; i++ {
		for j := 0; j < 3; j++ {
			h[i][j] /= h[2][2]
		}
	}
	return h, nil
}

// ProjectPoint projects one image pixel point to floor coordinates
// (metres), a port of geometry.project_point.
func ProjectPoint(h Matrix3, point ports.FloorPoint) (ports.FloorPoint, error) {
	w := h[2][0]*point.X + h[2][1]*point.Y + h[2][2]
	if math.Abs(w) < 1e-12 {
		return ports.FloorPoint{}, fmt.Errorf("point (%v, %v) projects to infinity (on the horizon line)", point.X, point.Y)
	}
	return ports.FloorPoint{
		X: (h[0][0]*point.X + h[0][1]*point.Y + h[0][2]) / w,
		Y: (h[1][0]*point.X + h[1][1]*point.Y + h[1][2]) / w,
	}, nil
}

// InvertHomography returns the inverse mapping (floor -> image),
// normalised so H[2][2] == 1; a port of geometry.invert_homography.
func InvertHomography(h Matrix3) (Matrix3, error) {
	inv, err := invert(h)
	if err != nil {
		return Matrix3{}, err
	}
	if math.Abs(inv[2][2]) < 1e-12 {
		return Matrix3{}, errors.New("homography inverse is singular")
	}
	for i := 0; i < 3; i++ {
		for j := 0; j < 3; j++ {
			inv[i][j] /= inv[2][2]
		}
	}
	return inv, nil
}

// Reprojection returns how well h reproduces the entered floor positions:
// every image point is projected through h and the Euclidean distance to
// its floor point (metres) is summarised as RMS and maximum over the
// correspondences.
func Reprojection(h Matrix3, correspondences []ports.FloorCorrespondence) (rms, maxErr float64, err error) {
	if len(correspondences) == 0 {
		return 0, 0, errors.New("no correspondences to reproject")
	}
	var sumSq float64
	for _, c := range correspondences {
		p, err := ProjectPoint(h, c.Image)
		if err != nil {
			return 0, 0, err
		}
		d := math.Hypot(p.X-c.Floor.X, p.Y-c.Floor.Y)
		sumSq += d * d
		if d > maxErr {
			maxErr = d
		}
	}
	return math.Sqrt(sumSq / float64(len(correspondences))), maxErr, nil
}
