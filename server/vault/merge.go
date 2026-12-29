package vault

import (
	"bytes"
	"strings"
	"unicode/utf8"
)

// Merge3 merges two edits of base, line by line. Each side's edit is a list
// of changed ranges; ranges that do not touch are both applied. Where both
// sides changed the same lines differently it keeps both versions (a's first,
// shared lines once), so text is never dropped and notes never get conflict
// markers. overlap reports that this happened.
func Merge3(base, a, b string) (merged string, overlap bool) {
	switch {
	case a == b || b == base:
		return a, false
	case a == base:
		return b, false
	}
	ids := map[string]int{}
	bl, be := lines(base, ids)
	al, ae := lines(a, ids)
	cl, ce := lines(b, ids)
	ha, hb := hunks(bl, al), hunks(bl, cl)

	var out []string
	pos := 0
	for len(ha) > 0 || len(hb) > 0 {
		// Start with whichever change comes first, then pull in every change
		// from the other side that touches it, and so on.
		var ga, gb []hunk
		if len(hb) == 0 || (len(ha) > 0 && !hb[0].before(ha[0])) {
			ga, ha = ha[:1], ha[1:]
		} else {
			gb, hb = hb[:1], hb[1:]
		}
		for grew := true; grew; {
			grew = false
			if len(ha) > 0 && len(gb) > 0 && ha[0].touches(gb[len(gb)-1]) {
				ga, ha, grew = append(ga, ha[0]), ha[1:], true
			}
			if len(hb) > 0 && len(ga) > 0 && hb[0].touches(ga[len(ga)-1]) {
				gb, hb, grew = append(gb, hb[0]), hb[1:], true
			}
		}
		lo, hi := len(bl.s), 0
		for _, h := range append(append([]hunk{}, ga...), gb...) {
			lo, hi = min(lo, h.lo), max(hi, h.hi)
		}
		out = append(out, bl.s[pos:lo]...)
		pos = hi
		va, vb := apply(bl, ga, lo, hi), apply(bl, gb, lo, hi)
		switch {
		case len(gb) == 0 || same(va.id, vb.id):
			out = append(out, va.s...)
		case len(ga) == 0:
			out = append(out, vb.s...)
		default:
			overlap = true
			out = append(out, union(va.s, va.id, vb.s, vb.id)...)
		}
	}
	merged = strings.Join(append(out, bl.s[pos:]...), "")
	// The final newline is merged like any other edit.
	eol := ae
	if ae == be {
		eol = ce
	}
	if !eol {
		merged = strings.TrimSuffix(merged, "\n")
	}
	return merged, overlap
}

// hunk says: base lines lo up to hi became these lines.
type hunk struct {
	lo, hi int
	text
}

func (h hunk) before(o hunk) bool { return h.lo < o.lo || (h.lo == o.lo && h.hi < o.hi) }

// touches: the two changes cannot both be applied as they are. Two inserts
// at the same spot touch; an insert at the edge of a changed range does not.
func (h hunk) touches(o hunk) bool {
	switch {
	case h.lo == h.hi && o.lo == o.hi:
		return h.lo == o.lo
	case h.lo == h.hi:
		return o.lo < h.lo && h.lo < o.hi
	case o.lo == o.hi:
		return h.lo < o.lo && o.lo < h.hi
	}
	return h.lo < o.hi && o.lo < h.hi
}

// hunks lists what changed from base to t.
func hunks(base, t text) []hunk {
	m := match(base.id, t.id)
	var out []hunk
	i, j := 0, 0
	for {
		k := i
		for k < len(m) && m[k] < 0 {
			k++
		}
		end := len(t.id)
		if k < len(m) {
			end = m[k]
		}
		if k > i || end > j {
			out = append(out, hunk{i, k, text{t.s[j:end], t.id[j:end]}})
		}
		if k >= len(m) {
			return out
		}
		i, j = k+1, end+1
	}
}

// apply returns base lines lo up to hi with one side's changes made.
func apply(base text, hs []hunk, lo, hi int) (t text) {
	for _, h := range hs {
		t.s = append(append(t.s, base.s[lo:h.lo]...), h.s...)
		t.id = append(append(t.id, base.id[lo:h.lo]...), h.id...)
		lo = h.hi
	}
	t.s, t.id = append(t.s, base.s[lo:hi]...), append(t.id, base.id[lo:hi]...)
	return t
}

// Mergeable says whether content is text that Merge3 can handle.
func Mergeable(b []byte) bool {
	return len(b) <= 2<<20 && utf8.Valid(b) && bytes.IndexByte(b, 0) < 0
}

type text struct {
	s  []string // lines, each ending in \n
	id []int    // the same lines as small integers
}

func lines(s string, ids map[string]int) (t text, eol bool) {
	if s == "" {
		return t, true
	}
	eol = strings.HasSuffix(s, "\n")
	if !eol {
		s += "\n"
	}
	t.s = strings.SplitAfter(s, "\n")
	t.s = t.s[:len(t.s)-1]
	t.id = make([]int, len(t.s))
	for i, l := range t.s {
		id, ok := ids[l]
		if !ok {
			id = len(ids)
			ids[l] = id
		}
		t.id[i] = id
	}
	return t, eol
}

func same(a, b []int) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// union keeps every line of both sides, lines they share once.
func union(as []string, a []int, bs []string, b []int) []string {
	m := match(a, b)
	var out []string
	j := 0
	for i := range a {
		if m[i] >= 0 {
			out = append(out, bs[j:m[i]]...)
			j = m[i] + 1
		}
		out = append(out, as[i])
	}
	return append(out, bs[j:]...)
}

// match returns for each line of a the line of b it pairs with, or -1: a longest
// common subsequence (Myers). Past maxEdits it stops looking and pairs nothing in
// the middle, which only makes a merge keep more lines.
func match(a, b []int) []int {
	m := make([]int, len(a))
	for i := range m {
		m[i] = -1
	}
	lo := 0
	for lo < len(a) && lo < len(b) && a[lo] == b[lo] {
		m[lo] = lo
		lo++
	}
	ha, hb := len(a), len(b)
	for ha > lo && hb > lo && a[ha-1] == b[hb-1] {
		ha--
		hb--
		m[ha] = hb
	}
	a, b = a[lo:ha], b[lo:hb]
	n, nb := len(a), len(b)
	if n == 0 || nb == 0 {
		return m
	}
	const maxEdits = 1500
	max := min(n+nb, maxEdits)
	off := max + 1
	v := make([]int, 2*max+3)
	var trace [][]int
	found := -1
search:
	for d := 0; d <= max; d++ {
		trace = append(trace, append([]int(nil), v[off-d-1:off+d+2]...))
		for k := -d; k <= d; k += 2 {
			var x int
			if k == -d || (k != d && v[off+k-1] < v[off+k+1]) {
				x = v[off+k+1]
			} else {
				x = v[off+k-1] + 1
			}
			y := x - k
			for x < n && y < nb && a[x] == b[y] {
				x++
				y++
			}
			v[off+k] = x
			if x >= n && y >= nb {
				found = d
				break search
			}
		}
	}
	if found < 0 {
		return m
	}
	x, y := n, nb
	for d := found; d > 0; d-- {
		prev := trace[d] // prev[k+d+1] is x on diagonal k after d-1 edits
		k := x - y
		pk := k - 1
		if k == -d || (k != d && prev[k-1+d+1] < prev[k+1+d+1]) {
			pk = k + 1
		}
		px := prev[pk+d+1]
		py := px - pk
		for x > px && y > py {
			x--
			y--
			m[lo+x] = lo + y
		}
		x, y = px, py
	}
	for x > 0 && y > 0 {
		x--
		y--
		m[lo+x] = lo + y
	}
	return m
}
