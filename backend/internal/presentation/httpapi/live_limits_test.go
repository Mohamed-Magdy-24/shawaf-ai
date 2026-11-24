package httpapi

import (
	"fmt"
	"testing"
)

func TestLiveSessionCapsRecover(t *testing.T) {
	l := sessionLimits{users: map[string]int{}, cameras: map[string]int{}}
	releases := []func(){}
	for i := 0; i < 4; i++ {
		r, e := l.acquire("user", "camera")
		if e != nil {
			t.Fatal(e)
		}
		releases = append(releases, r)
	}
	if _, e := l.acquire("user", "other"); e == nil {
		t.Fatal("per-user cap absent")
	}
	for _, r := range releases {
		r()
		r()
	}
	if l.total != 0 || len(l.users) != 0 || len(l.cameras) != 0 {
		t.Fatal("leaked slots")
	}
}
func TestCameraAndGlobalCaps(t *testing.T) {
	l := sessionLimits{users: map[string]int{}, cameras: map[string]int{}}
	releases := []func(){}
	for i := 0; i < 8; i++ {
		r, e := l.acquire(fmt.Sprint(i), "camera")
		if e != nil {
			t.Fatal(e)
		}
		releases = append(releases, r)
	}
	if _, e := l.acquire("extra", "camera"); e == nil {
		t.Fatal("camera cap absent")
	}
	for _, r := range releases {
		r()
	}
	for i := 0; i < 32; i++ {
		if _, e := l.acquire(fmt.Sprint(i), fmt.Sprint(i)); e != nil {
			t.Fatal(e)
		}
	}
	if _, e := l.acquire("33", "33"); e == nil {
		t.Fatal("global cap absent")
	}
}
