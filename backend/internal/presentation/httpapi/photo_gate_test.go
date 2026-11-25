package httpapi

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/png"
	"strings"
	"testing"
)

func TestSanitizePhotoRejectsHugePixelCount(t *testing.T) {
	// A tiny PNG header claiming 7900x7900 would need ~250 MB to decode; the pixel cap refuses it before decoding.
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewGray(image.Rect(0, 0, 200, 200))); err != nil {
		t.Fatal(err)
	}
	b := buf.Bytes()
	// patch IHDR width/height (bytes 16..23) to 7900 (0x1EDC) and leave the rest; DecodeConfig reads only the header
	b[16], b[17], b[18], b[19] = 0, 0, 0x1E, 0xDC
	b[20], b[21], b[22], b[23] = 0, 0, 0x1E, 0xDC
	binary.BigEndian.PutUint32(b[29:33], crc32.ChecksumIEEE(b[12:29])) // IHDR chunk CRC
	_, reason := sanitizePhoto(b)
	if !strings.Contains(reason, "too large") {
		t.Fatalf("expected too large, got %q", reason)
	}
}

func TestSanitizePhotoBusyWhenGateFull(t *testing.T) {
	var buf bytes.Buffer
	_ = png.Encode(&buf, image.NewGray(image.Rect(0, 0, 200, 200)))
	for i := 0; i < maxConcurrentPhotoDecodes; i++ {
		photoDecodeGate <- struct{}{}
	}
	_, reason := sanitizePhoto(buf.Bytes())
	for i := 0; i < maxConcurrentPhotoDecodes; i++ {
		<-photoDecodeGate
	}
	if !strings.Contains(reason, "busy") {
		t.Fatalf("expected busy, got %q", reason)
	}
	if _, reason := sanitizePhoto(buf.Bytes()); reason != "" {
		t.Fatalf("gate leaked: %q", reason)
	}
}
