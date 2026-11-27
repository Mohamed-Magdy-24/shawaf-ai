// Package zoneshift works out how much of each shift a zone was occupied. Pure functions: no I/O.
package zoneshift

import "time"

type Interval struct {
	ZoneID     string
	Start, End time.Time
}

type Shift struct {
	ID, Name         string
	StartMin, EndMin int
}

type Result struct {
	ShiftID, ShiftName string
	ZoneID             string
	OccupiedSeconds    float64
	AvailableSeconds   float64 // shift time that has already happened inside the window
}

func (r Result) Pct() float64 {
	if r.AvailableSeconds <= 0 {
		return 0
	}
	p := r.OccupiedSeconds / r.AvailableSeconds * 100
	if p > 100 {
		p = 100
	}
	return p
}

type span struct{ s, e time.Time }

func overlap(a, b span) float64 {
	s, e := a.s, a.e
	if b.s.After(s) {
		s = b.s
	}
	if b.e.Before(e) {
		e = b.e
	}
	if !e.After(s) {
		return 0
	}
	return e.Sub(s).Seconds()
}

// windowsOf lists every occurrence of the shift that touches [from, to], in the given location.
func windowsOf(sh Shift, loc *time.Location, from, to time.Time) []span {
	var out []span
	day := time.Date(from.In(loc).Year(), from.In(loc).Month(), from.In(loc).Day(), 0, 0, 0, 0, loc).AddDate(0, 0, -1)
	for ; day.Before(to); day = day.AddDate(0, 0, 1) {
		s := day.Add(time.Duration(sh.StartMin) * time.Minute)
		e := day.Add(time.Duration(sh.EndMin) * time.Minute)
		if sh.EndMin <= sh.StartMin {
			e = e.AddDate(0, 0, 1)
		}
		out = append(out, span{s, e})
	}
	return out
}

// Available is how much of the shift has already happened inside [from, to].
func Available(sh Shift, loc *time.Location, from, to time.Time) float64 {
	t := 0.0
	for _, w := range windowsOf(sh, loc, from, to) {
		t += overlap(w, span{from, to})
	}
	return t
}

// Compute returns one Result per shift and zone. Intervals of one zone never overlap in time, so seconds add up.
func Compute(shifts []Shift, zoneIDs []string, ivs []Interval, loc *time.Location, from, to time.Time) []Result {
	var out []Result
	win := span{from, to}
	for _, sh := range shifts {
		ws := windowsOf(sh, loc, from, to)
		avail := 0.0
		for _, w := range ws {
			avail += overlap(w, win)
		}
		for _, z := range zoneIDs {
			occ := 0.0
			for _, iv := range ivs {
				if iv.ZoneID != z {
					continue
				}
				for _, w := range ws {
					occ += overlap(span{iv.Start, iv.End}, span{w.s, w.e}) * boolf(overlap(w, win) > 0)
				}
			}
			if occ > avail {
				occ = avail
			}
			out = append(out, Result{ShiftID: sh.ID, ShiftName: sh.Name, ZoneID: z, OccupiedSeconds: occ, AvailableSeconds: avail})
		}
	}
	return out
}

func boolf(b bool) float64 {
	if b {
		return 1
	}
	return 0
}

// Crossing is a count of people through a gate in one time bucket.
type Crossing struct {
	Start   time.Time
	In, Out int
}

// CrossingResult is the in/out total of one shift. Net is In minus Out: the change in people inside, not a headcount.
type CrossingResult struct {
	ShiftID, ShiftName string
	In, Out            int
}

// CountByShift adds up crossings per shift. A bucket belongs to the shift occurrence that contains its start.
func CountByShift(shifts []Shift, cs []Crossing, loc *time.Location, from, to time.Time) []CrossingResult {
	out := make([]CrossingResult, 0, len(shifts))
	for _, sh := range shifts {
		r := CrossingResult{ShiftID: sh.ID, ShiftName: sh.Name}
		ws := windowsOf(sh, loc, from, to)
		for _, c := range cs {
			if c.Start.Before(from) || !c.Start.Before(to) {
				continue
			}
			for _, w := range ws {
				if !c.Start.Before(w.s) && c.Start.Before(w.e) {
					r.In += c.In
					r.Out += c.Out
					break
				}
			}
		}
		out = append(out, r)
	}
	return out
}
