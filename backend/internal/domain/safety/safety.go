// Package safety lists the safety rules the system knows and how far each can be trusted today.
package safety

type Rule struct {
	Key    string
	Title  string
	Status string // heuristic | needs_setup | needs_model
	Note   string
	// Live is true when the worker can raise this signal today.
	Live bool
}

// Rules is the catalogue. Keep it in step with ai-workers/worker/safety_rules.py (a test compares the keys).
var Rules = []Rule{
	{"fall", "Fall", "heuristic", "Watches for a person who goes from standing to lying and stays down. A geometry rule, tested on made-up tracks only, not on real falls.", true},
	{"blocked_exit", "Blocked walkway or exit", "needs_setup", "Raises a signal when a person stands in a drawn keep-clear area for too long. It only watches cameras that have an area drawn in Reports. Tested on made-up tracks only.", true},
	{"fight", "Rough fight guess", "heuristic", "Two or more people very close together and moving fast for a couple of seconds. It cannot tell a fight from a hug, sport or carrying a load, so expect false alarms. Never measured on real footage.", true},
	{"fire_smoke", "Fire and smoke", "needs_model", "The vote that turns noisy frames into one alarm is ready. No fire or smoke model is installed, so nothing can trigger it.", false},
	{"near_miss", "Vehicle near a person", "needs_model", "The distance rule is ready. No forklift or vehicle detector is installed, so nothing can trigger it.", false},
	{"ppe_zone", "Protective gear by zone", "needs_model", "Zone rules are stored. A trained helmet and vest model on real factory images is still needed.", false},
}

func Find(key string) (Rule, bool) {
	for _, r := range Rules {
		if r.Key == key {
			return r, true
		}
	}
	return Rule{}, false
}
