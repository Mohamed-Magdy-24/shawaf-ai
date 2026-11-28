// Package safety lists the safety rules the system knows and how far each can be trusted today.
package safety

import (
	"sync"
	"time"
)

type Rule struct {
	Key    string
	Title  string
	Status string // heuristic | needs_setup | needs_model
	Note   string
	// Live is true when the worker can raise this signal today.
	Live bool
	// WithModel is shown instead of Note while a worker reports the model for this rule is installed.
	WithModel string
}

// Rules is the catalogue. Keep it in step with ai-workers/worker/safety_rules.py (a test compares the keys).
var Rules = []Rule{
	{"fall", "Fall", "heuristic", "Watches for a person who goes from standing to lying and stays down. A geometry rule, tested on made-up tracks only, not on real falls.", true, ""},
	{"blocked_exit", "Blocked walkway or exit", "needs_setup", "Raises a signal when a person stands in a drawn keep-clear area for too long. It only watches cameras that have an area drawn in Reports. Tested on made-up tracks only.", true, ""},
	{"fight", "Rough fight guess", "heuristic", "Two or more people very close together and moving fast for a couple of seconds. It cannot tell a fight from a hug, sport or carrying a load, so expect false alarms. Never measured on real footage.", true, ""},
	{"fire_smoke", "Fire and smoke", "needs_model", "The vote that turns noisy frames into one alarm is ready. No fire or smoke model is installed, so nothing can trigger it.", false,
		"A fire and smoke detector trained on public images (D-Fire) is installed. Steam, dust and bright lights can look like smoke, and it was never tested on this factory's cameras. Treat every signal as a lead for a person to check."},
	{"head_cover", "Head cover (hair net or cap)", "needs_model", "Needs a detector trained on hair net images. None is installed, so nothing can trigger it.", false,
		"A detector trained on public images is installed. Check its per-class result in the model report: it was never tested on this factory's cameras, so every signal is a lead for a person to look at, not a verdict."},
	{"face_mask", "Face mask", "needs_model", "Needs a detector trained on face mask images. None is installed, so nothing can trigger it.", false,
		"A detector trained on public images is installed. Check its per-class result in the model report: it was never tested on this factory's cameras, so every signal is a lead for a person to look at, not a verdict."},
	{"smoking", "Cigarette in hand", "needs_model", "Needs a cigarette detector. None is installed, so nothing can trigger it.", false,
		"A cigarette detector trained on a small public set is installed. A cigarette is small on a wide camera view, so many will be missed, and it cannot tell lit from unlit. Treat every signal as a lead for a person to check."},
	{"near_miss", "Vehicle near a person", "needs_model", "The distance rule is ready. No forklift or vehicle detector is installed, so nothing can trigger it.", false,
		"Uses the general object model's car, truck, bus and motorcycle classes as a stand-in. It does not recognise forklifts or cranes by name and was never tested on this factory's cameras. Treat every signal as a lead for a person to check."},
	{"ppe_zone", "Protective gear by zone", "needs_model", "Zone rules are stored. A trained helmet and vest model on real factory images is still needed.", false,
		"A helmet and vest model is installed (the pretrained open one, or the detector trained in this project on public images). Neither was tested on this factory's cameras, and hats or hoods can fool them. On the pretrained model's own test it missed about 1 in 7 people without a helmet. Treat every signal as a lead for a person to check."},
}

func Find(key string) (Rule, bool) {
	for _, r := range Rules {
		if r.Key == key {
			return r, true
		}
	}
	return Rule{}, false
}

// Capabilities remembers which model-backed rules each site's worker said it can run. It is in memory on purpose:
// the worker repeats its report every minute, so a stopped worker stops being listed after Fresh.
type Capabilities struct {
	mu   sync.Mutex
	seen map[string]map[string]time.Time
	now  func() time.Time
}

const Fresh = 3 * time.Minute

func NewCapabilities() *Capabilities {
	return &Capabilities{seen: map[string]map[string]time.Time{}, now: time.Now}
}

// Report replaces what the site's worker can run. Only catalogue rules that need a model are kept.
func (c *Capabilities) Report(siteID string, keys []string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	m := map[string]time.Time{}
	for _, k := range keys {
		if r, ok := Find(k); ok && !r.Live && r.WithModel != "" {
			m[k] = c.now()
		}
	}
	c.seen[siteID] = m
}

// Has is true when the site's worker reported the rule recently.
func (c *Capabilities) Has(siteID, key string) bool {
	if c == nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	t, ok := c.seen[siteID][key]
	return ok && c.now().Sub(t) <= Fresh
}
