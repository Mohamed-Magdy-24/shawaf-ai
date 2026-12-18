package assistant

import "testing"

func TestParse(t *testing.T) {
	cat := Catalog{Zones: []string{"Warehouse", "Line 2"}, Classes: []string{"damaged pallet", "carton"}}
	cases := []struct {
		msg     string
		intent  Intent
		subject string
		days    int
	}{
		{"how many mask violations today?", IntentViolationsCount, "mask", 1},
		{"كام مخالفة كمامة امبارح؟", IntentViolationsCount, "mask", 1},
		{"show latest smoking violations", IntentViolationsList, "smok", 1},
		{"cartons this week", IntentProductionCount, "cartons_sealed", 7},
		{"كام كرتونة انتاج آخر 3 أيام", IntentProductionCount, "cartons_sealed", 3},
		{"list zones", IntentZonesList, "", 1},
		{"model status", IntentLearningStatus, "", 1},
		{"teach a class called damaged pallet: a pallet with broken boards", IntentCreateClass, "damaged pallet", 1},
		{"ضيف حاجة جديدة اسمها باليتة مكسورة", IntentCreateClass, "باليتة مكسورة", 1},
		{"assign damaged pallet to Warehouse", IntentAssignClass, "damaged pallet", 1},
		{"count carton in Line 2", IntentAssignClass, "carton", 1},
		{"retrain the model", IntentRequestRetrain, "", 1},
		{"what is the weather", IntentClarify, "", 1},
		{"assign something to somewhere", IntentClarify, "", 1},
		{"", IntentClarify, "", 1},
	}
	for _, c := range cases {
		got := Parse(c.msg, cat)
		if got.Intent != c.intent || got.Subject != c.subject || got.Days != c.days {
			t.Errorf("Parse(%q) = %+v, want intent=%s subject=%q days=%d", c.msg, got, c.intent, c.subject, c.days)
		}
	}
	if got := Parse("كام مخالفة امبارح", cat); !got.Yesterday {
		t.Errorf("yesterday not flagged: %+v", got)
	}
	if got := Parse("assign damaged pallet to Warehouse", cat); got.Target != "Warehouse" || got.Action != "watch" {
		t.Errorf("assign slots wrong: %+v", got)
	}
	if got := Parse("count carton in Line 2", cat); got.Action != "count" {
		t.Errorf("count action wrong: %+v", got)
	}
}
