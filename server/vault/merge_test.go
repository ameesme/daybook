package vault

import (
	"fmt"
	"math/rand"
	"strings"
	"testing"
)

func TestMerge3(t *testing.T) {
	for _, c := range []struct{ name, base, a, b, want string }{
		{"edits in different places", "one\ntwo\nthree\n", "ONE\ntwo\nthree\n", "one\ntwo\nTHREE\n", "ONE\ntwo\nTHREE\n"},
		{"same edit twice", "a\nb\n", "a\nc\n", "a\nc\n", "a\nc\n"},
		{"only a changed", "a\n", "a\nb\n", "a\n", "a\nb\n"},
		{"only b changed", "a\n", "a\n", "", ""},
		{"neighbouring lines edited", "- [ ] a\n- [ ] b\n", "- [x] a\n- [ ] b\n", "- [ ] a\n- [ ] b!\n", "- [x] a\n- [ ] b!\n"},
		{"both append", "a\n", "a\nfrom a\n", "a\nfrom b\n", "a\nfrom a\nfrom b\n"},
		{"both start an empty note", "", "- [ ] milk\n", "- [ ] bread\n", "- [ ] milk\n- [ ] bread\n"},
		{"same line edited both ways keeps both", "- [ ] call\n", "- [x] call\n", "- [ ] call mum\n", "- [x] call\n- [ ] call mum\n"},
		{"edit beats delete", "a\nb\nc\n", "a\nc\n", "a\nB\nc\n", "a\nB\nc\n"},
		{"delete and unrelated edit", "a\nb\nc\n", "a\nc\n", "a\nb\nC\n", "a\nC\n"},
		{"no final newline survives", "a", "a\nb", "a", "a\nb"},
		{"final newline added by one side", "a", "a\n", "a", "a\n"},
		{"insert vs append", "a\nb\n", "a\nx\nb\n", "a\nb\ny\n", "a\nx\nb\ny\n"},
	} {
		if got, _ := Merge3(c.base, c.a, c.b); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
}

func randomText(r *rand.Rand, n int) []string {
	out := make([]string, r.Intn(n))
	for i := range out {
		out[i] = fmt.Sprintf("line %d", r.Intn(12)) // few distinct lines: many repeats
	}
	return out
}

func edit(r *rand.Rand, in []string, tag string, n *int) []string {
	out := append([]string(nil), in...)
	for k := r.Intn(4); k > 0; k-- {
		i := r.Intn(len(out) + 1)
		if r.Intn(3) == 0 && len(out) > 0 {
			i %= len(out)
			out = append(out[:i], out[i+1:]...)
		} else {
			*n++
			out = append(out[:i], append([]string{fmt.Sprintf("%s-%d", tag, *n)}, out[i:]...)...)
		}
	}
	return out
}

func join(l []string) string {
	if len(l) == 0 {
		return ""
	}
	return strings.Join(l, "\n") + "\n"
}

func TestMatchIsACommonSubsequence(t *testing.T) {
	r := rand.New(rand.NewSource(1))
	for range 3000 {
		a, b := make([]int, r.Intn(40)), make([]int, r.Intn(40))
		for i := range a {
			a[i] = r.Intn(6)
		}
		for i := range b {
			b[i] = r.Intn(6)
		}
		m, last, got := match(a, b), -1, 0
		for i, j := range m {
			if j < 0 {
				continue
			}
			if j <= last || a[i] != b[j] {
				t.Fatalf("bad match %v for %v %v", m, a, b)
			}
			last = j
			got++
		}
		if want := lcsLen(a, b); got != want {
			t.Fatalf("match found %d common lines, the longest is %d: %v %v", got, want, a, b)
		}
	}
}

func lcsLen(a, b []int) int {
	d := make([][]int, len(a)+1)
	for i := range d {
		d[i] = make([]int, len(b)+1)
	}
	for i := range a {
		for j := range b {
			if a[i] == b[j] {
				d[i+1][j+1] = d[i][j] + 1
			} else {
				d[i+1][j+1] = max(d[i][j+1], d[i+1][j])
			}
		}
	}
	return d[len(a)][len(b)]
}

func TestMerge3NeverLosesAnInsertedLine(t *testing.T) {
	r := rand.New(rand.NewSource(2))
	n := 0
	for range 5000 {
		base := randomText(r, 20)
		a, b := edit(r, base, "a", &n), edit(r, base, "b", &n)
		sa, sb, s0 := join(a), join(b), join(base)
		got, _ := Merge3(s0, sa, sb)
		if x, _ := Merge3(s0, sa, s0); x != sa {
			t.Fatalf("merging with an unchanged side changed the text")
		}
		if x, _ := Merge3(s0, s0, sb); x != sb {
			t.Fatalf("merging with an unchanged side changed the text")
		}
		for _, l := range append(append([]string{}, a...), b...) {
			if strings.Contains(l, "-") && strings.Count(got, l+"\n") != 1 {
				t.Fatalf("inserted line %q appears %d times\nbase %q\na %q\nb %q\ngot %q", l, strings.Count(got, l+"\n"), s0, sa, sb, got)
			}
		}
	}
}

func TestMergeGivesUpGracefullyOnHugeDifferences(t *testing.T) {
	var a, b []string
	for i := range 5000 {
		a, b = append(a, fmt.Sprint("a", i)), append(b, fmt.Sprint("b", i))
	}
	got, overlap := Merge3("", join(a), join(b))
	if !overlap || got != join(a)+join(b) {
		t.Fatal("expected both texts, whole")
	}
}
