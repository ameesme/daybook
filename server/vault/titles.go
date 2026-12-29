package vault

import (
	"io"
	"os"
	"regexp"
	"strings"
	"unicode"
)

type title struct{ hash, text string }

var (
	leadRx  = regexp.MustCompile(`^\s*(#{1,6}\s+|[-*+] (\[[ xX]\] )?|>+ ?)`)
	linkRx  = regexp.MustCompile(`\[([^\]]+)\]\([^)]+\)`)
	marksRx = regexp.MustCompile("~~|`|\\*|</?u>")
	fenceRx = regexp.MustCompile("^\\s*(```|~~~)")
)

// Title is the first line of a note with words in it, past front matter and without its Markdown.
func Title(text string) string {
	lines := strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n")
	if lines[0] == "---" {
		for i, l := range lines[1:] {
			if l == "---" {
				lines = lines[i+2:]
				break
			}
		}
	}
	for _, l := range lines {
		if fenceRx.MatchString(l) {
			continue
		}
		l = linkRx.ReplaceAllString(leadRx.ReplaceAllString(l, ""), "$1")
		l = strings.TrimSpace(underscores(marksRx.ReplaceAllString(l, "")))
		if strings.ContainsFunc(l, func(r rune) bool { return unicode.IsLetter(r) || unicode.IsNumber(r) }) {
			if r := []rune(l); len(r) > 200 {
				l = string(r[:200])
			}
			return l
		}
	}
	return ""
}

// underscores drops the ones at the edge of a word; inside one they are part of a name.
func underscores(s string) string {
	word := func(r rune) bool { return r == '_' || unicode.IsLetter(r) || unicode.IsNumber(r) }
	rs := []rune(s)
	var out []rune
	for i, r := range rs {
		if r == '_' && (i == 0 || !word(rs[i-1]) || i == len(rs)-1 || !word(rs[i+1])) {
			continue
		}
		out = append(out, r)
	}
	return string(out)
}

// Titles names every Markdown note outside daily/ by its first line.
func (v *Vault) Titles() map[string]string {
	v.mu.Lock()
	seen, now := v.titles, map[string]title{}
	for _, p := range v.live {
		low := strings.ToLower(p)
		if !strings.HasPrefix(p, "daily/") && (strings.HasSuffix(low, ".md") || strings.HasSuffix(low, ".markdown")) {
			now[p] = title{hash: v.head(p)}
		}
	}
	v.mu.Unlock()
	out := make(map[string]string, len(now))
	for p, t := range now {
		if old, ok := seen[p]; ok && old.hash == t.hash {
			t = old
		} else if f, err := os.Open(v.abs(p)); err == nil {
			head, _ := io.ReadAll(io.LimitReader(f, 4096))
			f.Close()
			t.text = Title(strings.ToValidUTF8(string(head), ""))
		}
		now[p], out[p] = t, t.text
	}
	v.mu.Lock()
	v.titles = now
	v.mu.Unlock()
	return out
}
