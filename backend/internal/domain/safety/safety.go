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
	{"fire_smoke", "Fire and smoke", "needs_model", "The vote that turns noisy frames into one alarm is ready. No fire or smoke model is installed, so nothing can trigger it.", false, ""},
	{"near_miss", "Vehicle near a person", "needs_model", "The distance rule is ready. No forklift or vehicle detector is installed, so nothing can trigger it.", false,
		"Uses the general object model's car, truck, bus and motorcycle classes as a stand-in. It does not recognise forklifts or cranes by name and was never tested on this factory's cameras. Treat every signal as a lead for a person to check."},
	{"ppe_zone", "Protective gear by zone", "needs_model", "Zone rules are stored. A trained helmet and vest model on real factory images is still needed.", false,
		"A pretrained open helmet and vest model (Apache-2.0) is installed. It was never tested on this factory's cameras: on its authors' own test it missed about 1 in 7 people without a helmet, and hats or hoods can fool it. Treat every signal as a lead for a person to check."},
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
