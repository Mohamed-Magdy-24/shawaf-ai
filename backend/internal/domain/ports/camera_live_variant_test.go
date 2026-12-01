package ports

import "testing"

func TestLiveStreamVariantSwitchesOnlyKnownMakers(t *testing.T) {
	cases := []struct{ in, profile, want string }{
		{"rtsp://u:p@10.0.0.2:554/cam/realmonitor?channel=1&subtype=0", "sub", "rtsp://u:p@10.0.0.2:554/cam/realmonitor?channel=1&subtype=1"},
		{"rtsp://10.0.0.2/cam/realmonitor?channel=3&subtype=1", "main", "rtsp://10.0.0.2/cam/realmonitor?channel=3&subtype=0"},
		{"rtsp://10.0.0.2/Streaming/Channels/101", "sub", "rtsp://10.0.0.2/Streaming/Channels/102"},
		{"rtsp://10.0.0.2/Streaming/Channels/3302", "main", "rtsp://10.0.0.2/Streaming/Channels/3301"},
		{"rtsp://10.0.0.2/Streaming/Channels/1002?transportmode=unicast", "main", "rtsp://10.0.0.2/Streaming/Channels/1001?transportmode=unicast"},
		{"rtsp://10.0.0.2/h264/ch1/main/av_stream", "sub", "rtsp://10.0.0.2/h264/ch1/sub/av_stream"},
		{"rtsp://10.0.0.2/live/ch0", "sub", "rtsp://10.0.0.2/live/ch0"},
		{"rtsp://10.0.0.2/Streaming/Channels/101", "other", "rtsp://10.0.0.2/Streaming/Channels/101"},
		{"rtsp://10.0.0.2/Streaming/Channels/1", "sub", "rtsp://10.0.0.2/Streaming/Channels/1"},
	}
	for _, c := range cases {
		if got := LiveStreamVariant(c.in, c.profile); got != c.want {
			t.Errorf("%s %s: got %s want %s", c.in, c.profile, got, c.want)
		}
	}
}
