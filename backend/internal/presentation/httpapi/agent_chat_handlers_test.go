package httpapi

import "testing"

func TestAgentIntent(t *testing.T) {
	cases := map[string]string{
		"Where is Ahmed?": "where_person", "فين أحمد؟": "where_person",
		"violations today": "violations", "مخالفات النهاردة": "violations",
		"how many cartons today": "production", "الإنتاج النهاردة": "production",
		"camera status": "camera_status", "حالة الكاميرات": "camera_status",
		"unknown persons today": "unknown_persons",
		"what is the weather":   "unknown", "": "unknown",
	}
	for q, want := range cases {
		if got := agentIntent(q); got != want {
			t.Errorf("agentIntent(%q)=%s want %s", q, got, want)
		}
	}
}
