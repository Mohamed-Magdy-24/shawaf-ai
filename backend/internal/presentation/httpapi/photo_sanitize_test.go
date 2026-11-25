package httpapi

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"testing"
)

func testPNG(w, h int) []byte {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for x := 0; x < w; x++ {
		for y := 0; y < h; y++ {
			img.Set(x, y, color.RGBA{uint8(x), uint8(y), 90, 255})
		}
	}
	var b bytes.Buffer
	_ = png.Encode(&b, img)
	return b.Bytes()
}

func TestSanitizePhotoStripsTrailingPayload(t *testing.T) {
	good := testPNG(200, 200)
	poly := append(append([]byte{}, good...), []byte("<script>alert(1)</script>PK\x03\x04payload")...)
	out, reason := sanitizePhoto(poly)
	if reason != "" {
		t.Fatalf("valid image with trailing bytes rejected: %s", reason)
	}
	if bytes.Contains(out, []byte("<script>")) || bytes.Contains(out, []byte("PK\x03\x04")) {
		t.Fatal("trailing payload survived re-encoding")
	}
	if _, _, err := image.Decode(bytes.NewReader(out)); err != nil {
		t.Fatalf("output is not a valid image: %v", err)
	}
}

func TestSanitizePhotoRejects(t *testing.T) {
	if _, r := sanitizePhoto([]byte("#!/bin/sh\necho x\n")); r == "" {
		t.Fatal("shell script accepted")
	}
	if _, r := sanitizePhoto(testPNG(50, 50)); r == "" {
		t.Fatal("tiny image accepted")
	}
	trunc := testPNG(200, 200)
	trunc = trunc[:len(trunc)/2]
	if _, r := sanitizePhoto(trunc); r == "" {
		t.Fatal("truncated image accepted")
	}
}
