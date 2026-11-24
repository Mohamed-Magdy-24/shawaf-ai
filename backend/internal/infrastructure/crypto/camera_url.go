package crypto

import (
	"errors"
	"os"
	"strings"
)

const CameraPrefix = "enc:v1:"

func cameraKey() string { return os.Getenv("EDGED_ENCRYPTION_KEY") }
func EncryptCameraURL(raw string) (string, error) {
	if len(cameraKey()) < 32 {
		return "", errors.New("camera encryption key is required")
	}
	if strings.HasPrefix(raw, CameraPrefix) {
		return raw, nil
	}
	v, e := Encrypt(raw, cameraKey())
	if e != nil {
		return "", e
	}
	return CameraPrefix + v, nil
}
func DecryptCameraURL(raw string) (string, error) {
	if !strings.HasPrefix(raw, CameraPrefix) {
		return "", errors.New("camera URL must be migrated to encrypted storage")
	}
	if len(cameraKey()) < 32 {
		return "", errors.New("camera encryption key is required")
	}
	return Decrypt(strings.TrimPrefix(raw, CameraPrefix), cameraKey())
}
