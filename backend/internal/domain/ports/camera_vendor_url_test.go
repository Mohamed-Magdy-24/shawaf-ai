package ports

import "testing"

func TestHikvisionChannelsAboveThirtyTwoKeepTheirNumber(t *testing.T) {
	// IP cameras behind a Hikvision NVR sit on channels 33 and up: channel 33 sub stream is 3302.
	cases := map[int]string{1: "/Streaming/Channels/102", 8: "/Streaming/Channels/802", 33: "/Streaming/Channels/3302", 64: "/Streaming/Channels/6402", 256: "/Streaming/Channels/25602"}
	for ch, path := range cases {
		got := BuildVendorRTSPURL("HIKVISION", "10.0.0.9", 554, ch, "admin", "p@ss", "")
		want := "rtsp://admin:p%40ss@10.0.0.9:554" + path
		if got != want {
			t.Errorf("channel %d: %s want %s", ch, got, want)
		}
	}
	if got := BuildVendorRTSPURL("HIKVISION", "10.0.0.9", 0, 33, "", "", "/Streaming/Channels/3301"); got != "rtsp://10.0.0.9:554/Streaming/Channels/3301" {
		t.Errorf("a custom path wins: %s", got)
	}
}
