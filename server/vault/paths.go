package vault

import (
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/text/unicode/norm"
)

// CleanPath returns the one spelling of a vault path that every platform can store:
// relative, slash-separated, NFC, no hidden or reserved names.
func CleanPath(p string) (string, error) {
	p, err := cleanPath(p)
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrPath, err)
	}
	return p, nil
}

func cleanPath(p string) (string, error) {
	if !utf8.ValidString(p) {
		return "", errors.New("path is not UTF-8")
	}
	p = norm.NFC.String(p)
	if p == "" || len(p) > 512 {
		return "", errors.New("path is empty or too long")
	}
	for _, seg := range strings.Split(p, "/") {
		switch {
		case seg == "" || seg == "." || seg == "..":
			return "", fmt.Errorf("bad path segment %q", seg)
		case seg[0] == '.' || seg[len(seg)-1] == '~':
			return "", fmt.Errorf("hidden or backup name %q", seg)
		case seg != strings.TrimSpace(seg) || seg[len(seg)-1] == '.' || len(seg) > 255:
			return "", fmt.Errorf("name %q does not work on every platform", seg)
		}
		for _, r := range seg {
			if r < 0x20 || r == 0x7f || strings.ContainsRune(`\:*?"<>|`, r) {
				return "", fmt.Errorf("name %q has a character that does not work on every platform", seg)
			}
		}
	}
	return p, nil
}

// DayDir is the folder of one day: daily/2026/2026-12-26.
func DayDir(t time.Time) string {
	return "daily/" + t.Format("2006") + "/" + t.Format("2006-01-02")
}

// caseClash reports an existing path that the new one would collide with on a
// case-insensitive disk (macOS, Windows), comparing folder names too.
func caseClash(path string, live map[string]string) string {
	if other, ok := live[strings.ToLower(path)]; ok {
		if other != path {
			return other
		}
		return ""
	}
	segs := strings.Split(path, "/")
	for _, other := range live {
		o := strings.Split(other, "/")
		for i := 0; i < len(segs)-1 && i < len(o)-1; i++ {
			if !strings.EqualFold(segs[i], o[i]) {
				break
			}
			if segs[i] != o[i] {
				return other
			}
		}
	}
	return ""
}
